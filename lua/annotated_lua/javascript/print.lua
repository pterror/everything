-- A tree of JavaScript as text.
--
-- print(statements) -> text, marks. Both as pretty.lua gives them
--
-- Each node has `k`, and `at`, the byte of the Lua that it is from, if there is one. "?" marks what may be missing.
-- Expressions:
--   name { binding }: see names.lua. global { name }. this. undefined. string, number, boolean { value }
--   regular { source, flags }. template { parts }: texts and expressions. array { items }. spread { value }
--   object { items = { name, value, lead?, is_method? }[] }. arrow { params = binding[], body or value }
--   member { object, name, optional?, private? }   index { object, key, optional? }   call { f, args }   new { f, args }
--   unary { op, value }   binary { op, left, right }   logical { op, left, right }   conditional { test, yes, no }
-- Statements can have `lead`, a list of comments before them, `docs`, the lines of their JSDoc, each a text or
-- { before, binding, after }, `trail`, a comment behind
-- them, and `gap`, if an empty line is before them:
--   declare { keyword, target or targets, value?, last?, last_value? }: a binding, or a list of bindings and false; last: a
--     second one, in the head of a loop
--   set { target, op?, value }   step { target, op }: ++ or --   run { value }   return { value? }   throw { value }
--   if { test, body, orelse? }   for { first, test, step, body }: statements but for the test   break   continue
--   each { keyword, target or targets, has_default?, list, body }: has_default: each target is "" if there is none
--     while { test, body }   until { body, test }: do while not   block { body }
--   function { binding, params, body, is_exported? }   class { binding, fields?, params, body, methods, is_exported? }
--   comment: only its lead. import, export { text }
local names = require("annotated_lua.javascript.names")
local pretty = require("annotated_lua.javascript.pretty")

local ATOM, MEMBER, UNARY, POWER, CONDITIONAL, ARROW = 20, 18, 15, 14, 3, 2
local BINARY = { ["**"] = POWER, ["*"] = 13, ["/"] = 13, ["%"] = 13, ["+"] = 12, ["-"] = 12, ["<"] = 10, [">"] = 10, ["<="] = 10,
	[">="] = 10, ["==="] = 9, ["!=="] = 9, ["&&"] = 5, ["||"] = 4, ["??"] = 4 }
local LINE, SOFT, HARD = { line = " " }, { line = "" }, { hard = true }

-- Characters that nobody could see in the source.
local UNSEEN = { { 0x80, 0xA0 }, { 0xAD, 0xAD }, { 0x200B, 0x200F }, { 0x2028, 0x202E }, { 0x2060, 0x206F }, { 0xE000, 0xF8FF },
	{ 0xFEFF, 0xFEFF }, { 0xFFF0, 0xFFFB }, { 0xE0000, 0x10FFFF } }

local function quoted(text)
	local short = { ["\n"] = "\\n", ["\t"] = "\\t", ["\r"] = "\\r", ['"'] = '\\"', ["\\"] = "\\\\" }
	return '"' .. text:gsub('[%c"\\]', function(char)
		return short[char] or ("\\x%02x"):format(char:byte())
	end):gsub("[\xC2-\xF4][\x80-\xBF]+", function(char)
		local code = char:byte() % 2 ^ (7 - #char)
		for index = 2, #char do
			code = code * 64 + char:byte(index) % 64
		end
		for _, range in ipairs(UNSEEN) do
			if code >= range[1] and code <= range[2] then
				return ("\\u{%X}"):format(code)
			end
		end
	end) .. '"'
end

local function number_text(value)
	if value ~= value then
		return "NaN"
	elseif value == math.huge then
		return "Infinity"
	elseif value == math.floor(value) and math.abs(value) < 2 ^ 53 then
		return ("%d"):format(value)
	end
	for digits = 1, 17 do
		local text = ("%." .. digits .. "g"):format(value)
		if tonumber(text) == value then
			return (text:gsub("e([+-])0+", "e%1"):gsub("e%+", "e"))
		end
	end
end

local expression, statements

-- The precedence of a node. A name is one unless it's written as a negative number.
local function precedence(node)
	local kind = node.k
	if kind == "binary" or kind == "logical" then
		return BINARY[node.op]
	elseif kind == "conditional" then
		return CONDITIONAL
	elseif kind == "arrow" then
		return ARROW
	elseif kind == "unary" or kind == "number" and node.value < 0 then
		return UNARY
	elseif kind == "member" or kind == "index" or kind == "call" or kind == "new" then
		return MEMBER
	end
	return ATOM
end

local function part(node, least)
	local doc = expression(node)
	return precedence(node) < least and { "(", doc, ")" } or doc
end

local function join(docs, between)
	local list = {}
	for index, doc in ipairs(docs) do
		list[#list + 1] = index > 1 and between or nil
		list[#list + 1] = doc
	end
	return list
end

local function binding_name(binding)
	return binding.js
end

local function body_of(body)
	if #body == 0 then
		return "{}"
	end
	return { "{", { indent = { HARD, statements(body) } }, HARD, "}" }
end

local function parameters(params)
	local list = {}
	for index, binding in ipairs(params) do
		list[index] = binding_name(binding)
	end
	return table.concat(list, ", ")
end

local function comments(lines)
	local list = {}
	for _, line in ipairs(lines or {}) do
		-- false: an empty line between two comments
		list[#list + 1] = line and (line == "" and "//" or "// " .. line) or nil
		list[#list + 1] = HARD
	end
	return list
end

local function bracketed(open, docs, close, space)
	if #docs == 0 then
		return open .. close
	end
	local line = space and LINE or SOFT
	return { group = { open, { indent = { line, join(docs, { ",", LINE }) } }, { broken = "," }, line, close } }
end

local OPENS = { arrow = true, object = true, array = true }
local function arguments(args)
	local docs = {}
	for index, one in ipairs(args) do
		docs[index] = expression(one)
	end
	local last = args[#args]
	if last and OPENS[last.k] and not (last.k == "array" and #last.items == 0) then
		-- What opens at the end stays open there, instead of putting each argument on its own line.
		local all = { "(", join(docs, ", "), ")" }
		return { flat = all, full = all }
	end
	return bracketed("(", docs, ")")
end

local expressions = {}
function expressions.name(node) return binding_name(node.binding) end
function expressions.global(node) return node.name end
function expressions.this() return "this" end
function expressions.undefined() return "undefined" end
function expressions.null() return "null" end
function expressions.string(node) return quoted(node.value) end
function expressions.number(node) return node.text or number_text(node.value) end
function expressions.boolean(node) return tostring(node.value) end
function expressions.regular(node) return "/" .. node.source .. "/" .. node.flags end
function expressions.spread(node) return { "...", part(node.value, ARROW) } end
function expressions.template(node)
	local docs = { "`" }
	for _, one in ipairs(node.parts) do
		if type(one) == "string" then
			docs[#docs + 1] = quoted(one):sub(2, -2):gsub('\\"', '"'):gsub("`", "\\`"):gsub("%${", "\\${")
		else
			docs[#docs + 1] = { "${", expression(one), "}" }
		end
	end
	docs[#docs + 1] = "`"
	return docs
end
function expressions.array(node)
	local docs = {}
	for index, item in ipairs(node.items) do
		docs[index] = { #(item.lead or {}) > 0 and comments(item.lead) or "", part(item, ARROW) }
	end
	return bracketed("[", docs, "]")
end
function expressions.object(node)
	local docs = {}
	for index, item in ipairs(node.items) do
		local name = names.is_word(item.name) and item.name or quoted(item.name)
		local value = item.value
		local doc
		if item.is_method then
			doc = { name, "(", parameters(value.params), ") ", body_of(value.body) }
		elseif value.k == "name" and binding_name(value.binding) == name then
			doc = expression(value)
		else
			doc = { name, ": ", part(value, ARROW) }
		end
		docs[index] = { #(item.lead or {}) > 0 and comments(item.lead) or "", doc }
	end
	return bracketed("{", docs, "}", true)
end
function expressions.arrow(node)
	local head = "(" .. parameters(node.params) .. ") => "
	if node.body then
		return { head, body_of(node.body) }
	end
	local value = part(node.value, ARROW)
	return { head, node.value.k == "object" and { "(", value, ")" } or value }
end
function expressions.member(node)
	local name = node.private and "#" .. node.name or node.name
	local object = node.object.k == "number" and { "(", expression(node.object), ")" } or part(node.object, MEMBER)
	if not names.is_word(node.name) then
		return { object, node.optional and "?.[" or "[", quoted(name), "]" }
	end
	return { object, node.optional and "?." or ".", name }
end
function expressions.index(node)
	return { part(node.object, MEMBER), node.optional and "?.[" or "[", expression(node.key), "]" }
end
function expressions.call(node)
	return { part(node.f, MEMBER), arguments(node.args) }
end
function expressions.new(node)
	return { "new ", part(node.f, MEMBER), arguments(node.args) }
end
function expressions.unary(node)
	local value = part(node.value, UNARY)
	-- "- -x", not "--x"
	return { node.op, node.op == "-" and precedence(node.value) == UNARY and { "(", value, ")" } or value }
end
-- "x === y === z" is allowed, but nobody reads it right.
local COMPARES = { [9] = true, [10] = true }
function expressions.binary(node)
	local own = BINARY[node.op]
	local left, right = own, own + 1
	if node.op == "**" then
		left, right = POWER + 2, POWER
	elseif COMPARES[own] then
		left = own + (COMPARES[precedence(node.left)] and 2 or 0)
		right = own + 1 + (COMPARES[precedence(node.right)] and 1 or 0)
	end
	return { group = { part(node.left, left), " " .. node.op, { indent = { LINE, part(node.right, right) } } } }
end
-- is_flush: there is an indent around it already
function expressions.logical(node, is_flush)
	local own = BINARY[node.op]
	-- One operator several times is one list.
	local docs = {}
	local function add(one)
		if one.k == "logical" and one.op == node.op then
			add(one.left)
			add(one.right)
			return
		end
		local doc = expression(one)
		-- "??" may not stand next to the others without parentheses.
		local is_mixed = one.k == "logical" and one.op ~= node.op and (node.op == "??" or one.op == "??")
		docs[#docs + 1] = (is_mixed or precedence(one) < own) and { "(", doc, ")" } or doc
	end
	add(node)
	local rest = {}
	for index = 2, #docs do
		rest[#rest + 1] = { " " .. node.op, LINE, docs[index] }
	end
	return { group = { docs[1], is_flush and rest or { indent = rest } } }
end
function expressions.conditional(node)
	if node.no.k == "conditional" then
		local docs = { part(node.test, CONDITIONAL + 1), " ? ", part(node.yes, ARROW) }
		local rest, last = {}, node.no
		while last.k == "conditional" do
			rest[#rest + 1] = { LINE, ": ", part(last.test, CONDITIONAL + 1), " ? ", part(last.yes, ARROW) }
			last = last.no
		end
		rest[#rest + 1] = { LINE, ": ", part(last, ARROW) }
		return { group = { docs, { indent = rest } } }
	end
	return { group = { part(node.test, CONDITIONAL + 1), { indent = { LINE, "? ", part(node.yes, ARROW), LINE, ": ",
		part(node.no, ARROW) } } } }
end

function expression(node)
	local doc = expressions[node.k](node)
	return node.at and { { mark = node.at }, doc } or doc
end

local function docs_of(all)
	local lines = {}
	for index, line in ipairs(all) do
		local text = type(line) == "table" and line[1] .. binding_name(line[2]) .. line[3] or line
		-- TypeScript reads no tags after a ``` in JSDoc until a second one.
		lines[index] = (text:gsub("```", "\\`\\`\\`"))
	end
	if #lines == 1 then
		return { "/** " .. lines[1] .. " */", HARD }
	end
	local list = { "/**", HARD }
	for _, line in ipairs(lines) do
		list[#list + 1] = line == "" and " *" or " * " .. line
		list[#list + 1] = HARD
	end
	list[#list + 1] = " */"
	list[#list + 1] = HARD
	return list
end

local function target_of(node)
	if node.target then
		return binding_name(node.target)
	end
	local list = {}
	for index, binding in ipairs(node.targets) do
		list[index] = binding and binding_name(binding) .. (node.has_default and ' = ""' or "") or ""
	end
	return "[" .. table.concat(list, ", ") .. "]"
end

local SHORT = { set = true, step = true, run = true, ["return"] = true, throw = true, ["break"] = true, continue = true }
-- head { body }, or without braces if it is one short statement.
local function with_body(head, body)
	local only = #body == 1 and body[1]
	if only and SHORT[only.k] and #(only.lead or {}) == 0 and not only.trail and not only.docs then
		return { flat = { head, " ", statements(body) }, full = { head, " ", body_of(body) } }
	end
	return { head, " ", body_of(body) }
end

local kinds = {}
function kinds.declare(node)
	local export = node.is_exported and "export " or ""
	if node.last then
		return { "let " .. target_of(node) .. " = ", part(node.value, ARROW), ", " .. binding_name(node.last) .. " = ", part(node.last_value, ARROW), ";" }
	elseif not node.value then
		return export .. node.keyword .. " " .. target_of(node) .. ";"
	end
	return { export .. node.keyword .. " " .. target_of(node) .. " = ", part(node.value, ARROW), ";" }
end
function kinds.set(node)
	return { expression(node.target), " " .. (node.op or "") .. "= ", part(node.value, ARROW), ";" }
end
function kinds.default(node) return { "export default ", part(node.value, ARROW), ";" } end
function kinds.step(node) return { expression(node.target), node.op .. ";" } end
function kinds.run(node)
	local doc = expression(node.value)
	return { node.value.k == "object" and { "(", doc, ")" } or doc, ";" }
end
kinds["return"] = function(node)
	return node.value and { "return ", part(node.value, ARROW), ";" } or "return;"
end
function kinds.throw(node)
	return { "throw new Error(", expression(node.value), ");" }
end
kinds["break"] = function() return "break;" end
function kinds.continue() return "continue;" end
function kinds.block(node) return body_of(node.body) end
local function condition(test)
	local doc = test.k == "logical" and { test.at and { mark = test.at } or "", expressions.logical(test, true) } or expression(test)
	return { group = { "(", { indent = { SOFT, doc } }, SOFT, ")" } }
end
kinds["if"] = function(node)
	local head = { "if ", condition(node.test) }
	if not node.orelse then
		return with_body(head, node.body)
	end
	local docs = { head, " ", body_of(node.body) }
	local at = node
	while at.orelse do
		local only = #at.orelse == 1 and at.orelse[1]
		if only and only.k == "if" and #(only.lead or {}) == 0 then
			at = only
			docs[#docs + 1] = { " else if ", condition(at.test), " ", body_of(at.body) }
		else
			docs[#docs + 1] = { " else ", body_of(at.orelse) }
			break
		end
	end
	return docs
end
kinds["for"] = function(node)
	local function bare(one)
		local doc = kinds[one.k](one)
		if type(doc) == "string" then
			return (doc:gsub(";$", ""))
		end
		local copy = { unpack(doc) }
		copy[#copy] = type(copy[#copy]) == "string" and copy[#copy]:gsub(";$", "") or copy[#copy]
		return copy
	end
	return with_body({ "for (", bare(node.first), "; ", expression(node.test), "; ", bare(node.step), ")" }, node.body)
end
function kinds.each(node)
	return with_body({ "for (" .. node.keyword .. " " .. target_of(node) .. " of ", part(node.list, ARROW), ")" }, node.body)
end
kinds["while"] = function(node)
	return with_body({ "while ", condition(node.test) }, node.body)
end
function kinds.forever(node) return { "for (;;) ", body_of(node.body) } end
kinds["until"] = function(node)
	return { "do ", body_of(node.body), " while ", condition(node.test), ";" }
end
kinds["function"] = function(node)
	return { (node.is_exported and "export " or "") .. (node.is_default and "default " or "") .. "function "
		.. binding_name(node.binding) .. "(" .. parameters(node.params) .. ") ", body_of(node.body) }
end
function kinds.method(node)
	return { (node.is_static and "static " or "") .. (node.private and "#" or "") .. node.name .. "(" .. parameters(node.params) .. ") ",
		body_of(node.body) }
end
function kinds.class(node)
	return { (node.is_exported and "export " or "") .. "class " .. binding_name(node.binding) .. " ", body_of(node.body) }
end
function kinds.comment() return nil end
function kinds.text(node) return node.text end

function statements(list)
	local docs = {}
	for index, node in ipairs(list) do
		if index > 1 then
			docs[#docs + 1] = HARD
			if node.gap then
				docs[#docs + 1] = HARD
			end
		end
		local lead = comments(node.lead)
		local doc = kinds[node.k](node)
		if not doc and not node.docs then
			-- Only comments: without the last new line.
			lead[#lead] = nil
		end
		docs[#docs + 1] = lead
		if node.docs then
			local text = docs_of(node.docs)
			if not doc then
				text[#text] = nil
			end
			docs[#docs + 1] = text
		end
		docs[#docs + 1] = node.at and { mark = node.at } or nil
		docs[#docs + 1] = doc
		docs[#docs + 1] = node.trail and " // " .. node.trail or nil
	end
	return docs
end

return function(list)
	return pretty.print({ statements(list), HARD })
end
