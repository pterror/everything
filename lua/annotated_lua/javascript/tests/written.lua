-- What the compiler says of what it can't compile.
--
-- refused: { { name in refusals.lua, code, the place that it points at, the file "two" that it requires? } }.
--   fixed: the same after doing what the help says, and fixed_other for "two". It has to compile.
--   Code without `return M` stands in the function f of a module, with parameters whose names say their types: the frame.
local M = {}

M.frame = [[
local texts = require("unicode.text_operations")
local M = {}
--: Circle = { kind = "circle", r = Number }
--: Text = { kind = "text", s = String }
--: Shape = OneOf(Circle, Text)
--: Rec = { n = Optional(Number), s = Optional(String), on = Boolean, inner = Optional(Rec) }
function M.f(text, n, list, words, map, set, on, maybe, maybe_n, rec, shape, call, get)
	--: is(text, String)
	--: is(n, Number)
	--: is(list, List(Number))
	--: is(words, List(String))
	--: is(map, Map(String, Number))
	--: is(set, Set(String))
	--: is(on, Boolean)
	--: is(maybe, Optional(String))
	--: is(maybe_n, Optional(Number))
	--: is(rec, Rec)
	--: is(shape, Shape)
	--: is(call, Function({ String }, {}))
	--: is(get, Function({}, { Number }))
%s
end
return M
]]

local CLASS = [[
local M = {}
local C = {}
C.__index = C
function M.new(n)
	--: is(n, Number)
	return setmetatable({ n = n }, C)
end
%s
M.C = C
return M
]]
local function in_class(text)
	--: is(text, String)
	--: returns(String)
	return (CLASS:gsub("%%s", function() return text end))
end

M.refused = {
	{ "text_length", "return #text", "#text", fixed = [=[return text == ""]=] },
	{ "text_function", "return text:sub(1, 2)", "text:sub(1, 2)", fixed = [=[return texts.starts_with(text, "ab")]=] },
	{ "text_function", "return text:lower()", "text:lower()", fixed = [=[return texts.lowercase_ascii(text)]=] },
	{ "text_position", "return (text:find(\"a\"))", "text:find(\"a\")", fixed = [=[if text:find("a") then call(text) end]=] },
	{ "text_position", "if text:find(\"a\", 3) then call(text) end", "3", fixed = [=[if text:find("a") then call(text) end]=] },
	{ "pattern", "return text:match(\"%f[a]\")", "\"%f[a]\"", fixed = [=[return text:match("%a+")]=] },
	{ "pattern", "return text:match(\"^.\")", "\"^.\"", fixed = [=[return text:match("^%a")]=] },
	{ "pattern", "return (text:gsub(\"%s*\", \"\"))", "\"%s*\"", fixed = [=[return (text:gsub("%s+", ""))]=] },
	{ "computed_pattern", "return text:match(text)", "text", fixed = [=[return text:find(text, 1, true) ~= nil]=] },
	{ "captures", "for a, b in text:gmatch(\"%a+\") do call(a .. (b or \"\")) end", "b", fixed = [=[for a, b in text:gmatch("(%a+)=(%a+)") do call(a .. b) end]=] },
	{ "replacement", "return (text:gsub(\"a\", function() return \"b\" end))", "function() return \"b\" end", fixed = [=[return (text:gsub("a", "b"))]=] },
	{ "count_of_gsub", "local new, count = text:gsub(\"a\", \"b\") call(new) return count", "text:gsub(\"a\", \"b\")", fixed = [=[local new = (text:gsub("a", "b")) call(new)]=] },
	{ "format", "return (\"%5.2f\"):format(n)", "(\"%5.2f\"):format(n)", fixed = [=[return ("%d"):format(n)]=] },
	{ "format", "return (\"%02d\"):format(n)", "n", fixed = [=[return ("%d"):format(n)]=] },
	{ "format", "return (\"%x\"):format(n)", "(\"%x\"):format(n)", fixed = [=[return ("%d"):format(n)]=] },
	{ "format", "return (\"%5s\"):format(text)", "(\"%5s\"):format(text)", fixed = [=[return ("%s"):format(text)]=] },
	{ "to_text", "return tostring(call)", "tostring(call)", fixed = [=[call("") return "call"]=] },
	{ "to_text", "return (\"%s\"):format(words)", "words", fixed = [=[return ("%s%s%s"):format(maybe, n, on)]=] },
	{ "unknown_order", "table.sort(list, function(a, b) return a < b end) local function less(a, b) return a < b end return less", "a < b", fixed = [=[local function less(a, b) --: is(a, String) is(b, String)
return a < b end return less]=] },
	{ "begun_filled", "local M = { name = \"two\" }\nreturn M\n", "{ name = \"two\" }", fixed = "local M = {}\nM.name = \"two\"\nreturn M\n" },
	{ "class_function", "local two = require(\"two\")\nlocal M = {}\nfunction M.f() return two.new().make(\"x\") end\nreturn M\n", "two.new().make", "local M = {}\nlocal C = {}\nC.__index = C\nfunction M.new() return setmetatable({ n = 1 }, C) end\nfunction C.make(x) --: is(x, String)\nreturn x end\nM.C = C\nreturn M\n", fixed = "local two = require(\"two\")\nlocal M = {}\nfunction M.f() return two.C.make(\"x\") end\nreturn M\n" },
	{ "method_call", "local o = {} o.f = function(a, b) return b or \"none\" end call(o:f(\"x\"))", "o:f(\"x\")", fixed = [=[local o = {} o.f = function(a, b) return b or "none" end call(o.f(nil, "x"))]=] },
	{ "unknown_table", "local function f(m) --: is(m, Number)\nif m > 1 then return { m } end return {} end return #f(n)", "{}", fixed = [=[local function f(m) --: is(m, Number)
	--: returns(List(Number))
if m > 1 then return { m } end return {} end
return #f(n)]=] },
	{ "unknown_table", "local function at(t, k) return t[k] end return at", "t[k]", fixed = [=[local function at(t, k) --: is(t, Map(String, Number))
return t[k] end return at]=] },
	-- A parameter without a type may be anything, but not nil.
	{ "two_tables", "local t = {} t[1] = 3 t.x = 4 return t.x", "{}", fixed = [=[local t, x = {}, 4 t[1] = 3 return x + #t]=] },
	{ "without_key", "local m = { 5 } --: is(m, Map(Number, Number))\nreturn m", "5", fixed = [=[local m = { [1] = 5 } --: is(m, Map(Number, Number))
return m]=] },
	{ "two_tables", "local t = { 1, 2, size = 3 } return t.size", "size = 3", fixed = [=[local t, size = { 1, 2 }, 3 return size + #t]=] },
	{ "to_text", "return tostring(words)", "tostring(words)", fixed = [=[return table.concat(words, " ")]=] },
	{ "the checker", [=[
local M = {}
local A = {}
A.__index = A
function M.new() return setmetatable({ n = 0 }, A) end
function A:fill(list)
	--: is(list, List(Number))
	list[#list + 1] = self.n
end
function M.f()
	local map = {}
	--: is(map, Map(Number, Number))
	M.new():fill(map)
end
return M
]=], "map", fixed = [=[
local M = {}
local A = {}
A.__index = A
function M.new() return setmetatable({ n = 0 }, A) end
function A:fill(list)
	--: is(list, List(Number))
	list[#list + 1] = self.n
end
function M.f()
	local map = {}
	--: is(map, List(Number))
	M.new():fill(map)
end
return M
]=] },
	{ "the checker", "local numbers = {} --: is(numbers, Map(Number, Number))\nnumbers = list return numbers[1]", "list", fixed = [=[local numbers = {} --: is(numbers, List(Number))
numbers = list return numbers[1]]=] },
	{ "the checker", "local function first(l) --: is(l, List(Number))\nreturn l[1] end local m = {} --: is(m, Map(Number, Number))\nreturn first(m)", "m", fixed = [=[local function first(l) --: is(l, List(Number))
return l[1] end local m = {} --: is(m, Map(Number, Number))
local new = {} --: is(new, List(Number))
for _, one in pairs(m) do new[#new + 1] = one end return first(new)]=] },
	{ "the checker", "local function get_it() return list end local m = get_it() --: is(m, Map(Number, Number))\nreturn m[1]", "get_it()", fixed = [=[local function get_it() return list end local m = get_it() --: is(m, List(Number))
return m[1]]=] },
	{ "the checker", "local r = { m = {} } --: is(r, { m = Map(Number, Number) })\nr.m = list", "list", fixed = [=[local r = { m = {} } --: is(r, { m = List(Number) })
r.m = list]=] },
	{ "the checker", "local r = { m = list } --: is(r, { m = Map(Number, Number) })\nreturn r.m[1]", "list", fixed = [=[local r = { m = list } --: is(r, { m = List(Number) })
return r.m[1]]=] },
	{ "the checker", "local function g(l) --: is(l, List(List(Number)))\nreturn l[1] end local t = {} --: is(t, List(Map(Number, Number)))\nreturn g(t)", "t", fixed = [=[local function g(l) --: is(l, List(Map(Number, Number)))
return l[1] end local t = {} --: is(t, List(Map(Number, Number)))
return g(t)]=] },
	{ "the checker", "local function g(m) --: is(m, OneOf(Map(Number, Number), String))\nreturn m end return g(list)", "list", fixed = [=[local function g(m) --: is(m, OneOf(List(Number), String))
return m end return g(list)]=] },
	{ "the checker", "local function g(f) --: is(f, Function({ Map(Number, Number) }, { Number }))\nreturn f({}) end return g(function(l) --: is(l, List(Number))\nreturn #l end)", nil, fixed = [=[local function g(f) --: is(f, Function({ List(Number) }, { Number }))
return f({}) end return g(function(l) --: is(l, List(Number))
return #l end)]=] },
	{ "the checker", "--: One = { m = List(Number) }\n--: Two = { m = Map(Number, Number) }\n--: extends(One, Two)\nlocal r = { m = list } --: is(r, One)\nlocal s = r --: is(s, Two)\nreturn s.m[1]", "r",
		fixed = [=[--: One = { m = List(Number) }
--: Two = { m = List(Number) }
--: extends(One, Two)
local r = { m = list } --: is(r, One)
local s = r --: is(s, Two)
return s.m[1]]=] },
	{ "text_function", "return text:rep(n)", "text:rep(n)", fixed = [=[return texts.is_repetition_of(text, "a"), text:rep(3)]=] },
	{ "the checker", "return #map", "#map", fixed = [=[local keys = {} --: is(keys, List(String))
for key in pairs(map) do keys[#keys + 1] = key end return #keys]=] },
	{ "keyed_list", "local names = { [1] = \"one\", [7] = \"seven\" } return names", "[1] = \"one\"", fixed = [=[local names = { [1] = "one", [7] = "seven" } --: is(names, Map(Number, String))
return names]=] },
	{ "twice", "local function f(g) --: is(g, Function({}, { Optional(OneOf(Number, Boolean)) }))\nreturn n > 1 and (g() or 1) end return f", "g()", fixed = [=[local function f(g) --: is(g, Function({}, { Optional(OneOf(Number, Boolean)) }))
local given = g() return n > 1 and (given or 1) end return f]=] },
	{ "item_twice", "return get() > 1 and list[n] and list[n] + 1", "list[n]", fixed = [=[local item = list[n] return get() > 1 and item and item + 1]=] },
	{ "item_twice", "if list[n] then return list[n] + 1 end", "list[n]", fixed = [=[local item = list[n] if item then return item + 1 end]=] },
	{ "item_twice", "map[text] = map[text] or 1 return map[text] + 1", "map[text]", fixed = [=[local value = map[text] or 1 map[text] = value return value + 1]=] },
	{ "item_twice", "if on then map[text] = 1 else map[text] = 2 end return map[text] + 1", "map[text]",
		fixed = [=[local value = on and 1 or 2 map[text] = value return value + 1]=] },
	-- In the second round, this isn't the item that was tested any more.
	{ "the checker", "if map[text] then for i = 1, 3 do n = n + map[text] map[text] = 5 end end return n", "map[text]",
		fixed = [=[local value = map[text] if value then for i = 1, 3 do n = n + value value = 5 map[text] = value end end return n]=] },
	{ "item_twice", "for i in ipairs(list) do list[i] = 2 n = n + list[i] end", "list[i]", fixed = [=[for i in ipairs(list) do local item = 2 list[i] = item n = n + item end]=] },
	{ "maybe_apart", "list[n] = 1", "list[n]", fixed = [=[list[#list + 1] = 1]=] },
	{ "maybe_apart", "for i = 1, 3 do if i ~= n then list[i] = 1 end end", "list[i]", fixed = [=[for i = 1, 3 do if i ~= n then list[#list + 1] = 1 end end]=] },
	{ "maybe_apart", "local new = {} local function put(i) new[i] = text end put(1)", "new[i]", fixed = [=[local new = {} --: is(new, Map(Number, String))
local function put(i) new[i] = text end put(1)]=] },
	{ "unknown_results", "local h = { f = function(f) local a = f() call(a) end } h.f(function() return \"a\", \"b\" end)", "f()", fixed = [=[local function h(f) --: is(f, Function({}, { String, String }))
local a = f() call(a) end h(function() return "a", "b" end)]=] },
	{ "read_late", "local function set() n = 2 return 1 end return n + set()", "n", fixed = [=[local function set() n = 2 return 1 end local one = set() return n + one]=] },
	{ "changed_length", "local new = {} --: is(new, List(Number))\nlocal function add() new[#new + 1] = 1 return maybe_n end new[#new + 1] = add()", "add()", fixed = [=[local new = {} --: is(new, List(Number))
local function add() new[#new + 1] = 1 return maybe_n end local item = add() new[#new + 1] = item]=] },
	{ "added_in_loop", "for k in pairs(map) do map[k .. \"x\"] = 1 end", "map[k .. \"x\"]", fixed = [=[local more = {} for k in pairs(map) do more[#more + 1] = k .. "x" end for _, k in ipairs(more) do map[k] = 1 end]=] },
	{ "gap", "list[1] = nil", "list[1]", fixed = [=[table.remove(list, 1)]=] },
	{ "maybe_gap", "list[1] = maybe_n", "maybe_n", fixed = [=[if maybe_n then list[1] = maybe_n end]=] },
	{ "maybe_gap", "local new = { n, maybe_n } return new", "maybe_n", fixed = [=[local new = { n } if maybe_n then new[2] = maybe_n end return new]=] },
	{ "iterator", "local function next_one() return maybe_n end for one in next_one do call((\"%d\"):format(one)) end", "next_one", fixed = [=[local items = {} --: is(items, List(Number))
local one = get() while one > 0 do items[#items + 1] = one one = get() end for _, item in ipairs(items) do call(("%d"):format(item)) end]=] },
	{ "step", "for i = 1, 9, n do call((\"%d\"):format(i)) end", "n", fixed = [=[local i = 1 while i <= 9 do call(("%d"):format(i)) i = i + n end]=] },
	{ "library", "return tonumber(text)", "tonumber(text)", fixed = [=[return n]=] },
	{ "library", "return next(map)", "next(map)", fixed = [=[return next(map) == nil]=] },
	{ "library", "return math.log(n, 2)", "math.log(n, 2)", fixed = [=[return math.log(n) / math.log(2)]=] },
	{ "library_value", "local lower = { f = math.floor } return lower", "math.floor", fixed = [=[local lower = { f = function(x) --: is(x, Number)
return math.floor(x) end } return lower]=] },
	{ "error_level", "error(\"no\")", "error(\"no\")", fixed = [=[error("no", 0)]=] },
	{ "assert_message", "local function why() return text end assert(on, why())", "why()", fixed = [=[local function why() return text end if not on then error(why(), 0) end]=] },
	{ "syntax", "return function(...) return ... end", "function(...) return ... end", fixed = [=[return function(all) --: is(all, List(Number))
return all[1] end]=] },
	{ "syntax", "repeat local x = n if x > 3 then continue end n = n + 1 until x > 5", "repeat local x = n if x > 3 then continue end n = n + 1 until x > 5", fixed = [=[repeat local x = n if x <= 3 then n = n + 1 end until x > 5]=] },
	{ "bytes", "return text == \"\\255\"", "\"\\255\"", fixed = [=[return text == "\u{ff}"]=] },
	{ "define_here", "local t = { } function t.g() return 1 end return t.g()", "t.g", fixed = [=[local t = { g = function() return 1 end } return t.g()]=] },
	{ "require_here", "local late = require(\"unicode.text_operations\") return late.lowercase_ascii(text)", "require(\"unicode.text_operations\")", fixed = [=[return texts.lowercase_ascii(text)]=] },
	{ "captured_parameter", "local function go(k, f) --: is(k, Number)\n--: is(f, Function({}, { Number }))\nif k < 1 then return f() end return go(k - 1, function() return k end) end return go(n, get)", "k", fixed = [=[for k = n, 1, -1 do if k == 3 then return k end end return get()]=] },
	{ "stale", "if rec.inner == nil and get() > 1 and rec.inner then return rec.inner.s end", "rec.inner", fixed = [=[if rec.inner == nil and get() > 1 then local inner = rec.inner if inner then return inner.s end end]=] },
	{ "endless", [[
local M = {}
local even = nil
--: is(even, Optional(Function({ Number }, { Boolean })))
local function odd(n)
	--: is(n, Number)
	if n == 0 or not even then return false end
	return even(n - 1)
end
even = function(n)
	if n == 0 then return true end
	return odd(n - 1)
end
function M.f(n)
	--: is(n, Number)
	return odd(n)
end
return M
]], "return odd(n - 1)", fixed = [=[while n > 1 do n = n - 2 end return n == 0]=] },
	{ "endless", [[
local M = {}
function M.even(n)
	--: is(n, Number)
	--: returns(Boolean)
	if n == 0 then return true end
	return M.odd(n - 1)
end
function M.odd(n)
	--: is(n, Number)
	--: returns(Boolean)
	if n == 0 then return false end
	return M.even(n - 1)
end
return M
]], "return M.even(n - 1)", fixed = [=[while n > 1 do n = n - 2 end return n == 0]=] },
	{ "class_inside", "local C = {} C.__index = C return setmetatable({ n = n }, C)", "{}", fixed = in_class("function M.f(n) --: is(n, Number)\nreturn M.new(n) end") },
	{ "class_field", in_class("C.limit = 3"), "C.limit = 3", fixed = in_class("local limit = 3\nfunction C:fits() return self.n < limit end") },
	{ "only_nil", [[
local M = {}
local C = {}
C.__index = C
function M.new() return setmetatable({ held = nil }, C) end
function C:has() return self.held ~= nil end
M.C = C
return M
]], "nil", fixed = [=[
local M = {}
local C = {}
C.__index = C
function M.new()
	local held = nil --: is(held, Optional(Number))
	return setmetatable({ held = held }, C)
end
function C:has() return self.held ~= nil end
M.C = C
return M
]=] },
	{ "the checker", [[
local two = require("two")
local M = {}
function M.f()
	local one = two.new(1)
	one.n = "text"
	return one
end
return M
]], "one.n", in_class("function C:get() return self.n end"), fixed = [=[
local two = require("two")
local M = {}
function M.f()
	local one = two.new(1)
	one.n = "text"
	return one
end
return M
]=], fixed_other = [=[
local M = {}
local C = {}
C.__index = C
function M.new(n)
	--: is(n, OneOf(Number, String))
	return setmetatable({ n = n }, C)
end
M.C = C
return M
]=] },
	{ "method_value", in_class("function C:get() return self.n end\nfunction C:give() return C.get end"), "C.get", fixed = in_class("function C:get() return self.n end\nfunction C:give() return function() return self:get() end end") },
	{ "self_set", in_class("function C:other(one) --: is(one, C)\nself = one return self.n end"), "self", fixed = in_class("function C:other(one) --: is(one, C)\nlocal it = one return it.n end") },
	{ "constructor_value", in_class("function M.maker() return M.new end"), "M.new", fixed = in_class("function M.maker() return function(n) --: is(n, Number)\nreturn M.new(n) end end") },
	{ "module_value", in_class("function M.all() return M end"), "M", fixed = in_class("function M.all() return M.new(1) end") },
	{ "interface_used_as_value", [=[
local M = {}
local Clock = {} --: is_interface(Clock)
function Clock.get_time()
	--: returns(Number)
end
function M.f()
	return Clock
end
M.Clock = Clock
return M
]=], "Clock", fixed = [=[
local M = {}
local Clock = {} --: is_interface(Clock)
function Clock.get_time()
	--: returns(Number)
end
function M.f()
	return Clock.get_time
end
M.Clock = Clock
return M
]=] },
	{ "type_of_interface_member", [=[
local M = {}
local Clock = {} --: is_interface(Clock)
function Clock.get_time()
	--: returns(Number)
end
function M.f(member)
	--: is(member, InterfaceMember)
	return type(member) == "function"
end
M.Clock = Clock
return M
]=], "type(member)", fixed = [=[
local M = {}
local Clock = {} --: is_interface(Clock)
function Clock.get_time()
	--: returns(Number)
end
function M.f(member)
	--: is(member, InterfaceMember)
	return member == Clock.get_time
end
M.Clock = Clock
return M
]=] },
	{ "module_field", in_class("M.count = 0\nfunction M.set() M.count = 1 end"), "M.count", fixed = in_class("local count = 0\nfunction M.set() count = 1 return count end") },
	{ "module_result", "local M = 1\nreturn M + 1\n", "M + 1", fixed = [=[local M = {}
M.one = 1
return M
]=] },
	{ "part_of_list", "return table.concat(words, \", \", 1, 2)", nil, fixed = [=[local part = {} for index, word in ipairs(words) do if index <= 2 then part[#part + 1] = word end end return table.concat(part, ", ")]=] },
	{ "module_function", "local M = 1\nlocal function f() return M end\nreturn f\n", "f", fixed = "local M = 1\nreturn function() return M end\n" },
	{ "browser_function", [[
local M = {}
local browsers = require("web.browser")
function M.f(controller)
	--: is(controller, browsers.AbortController)
	return controller.abort
end
return M
]], "controller.abort", fixed = [=[
local M = {}
local browsers = require("web.browser")
function M.f(controller)
	--: is(controller, browsers.AbortController)
	if not controller.abort then return nil end
	return function() controller.abort() end
end
return M
]=] },
}

return M
