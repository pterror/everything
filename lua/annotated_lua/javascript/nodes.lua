-- Nodes of JavaScript that are made in many places. print.lua says what each has.
local nodes = { UNDEFINED = { k = "undefined" }, NULL = { k = "null" }, FALSE = { k = "boolean", value = false } }
local names = require("annotated_lua.javascript.names")

function nodes.number(value)
	return { k = "number", value = value }
end
function nodes.field(object, name, at)
	return { k = "member", object = object, name = names.field(name), at = at }
end
function nodes.array(items, at)
	return { k = "array", items = items, at = at }
end
function nodes.binary(op, left, right, at)
	return { k = "binary", op = op, left = left, right = right, at = at }
end
function nodes.differs(left, right)
	return nodes.binary("!==", left, right)
end
function nodes.both(left, right)
	return { k = "logical", op = "&&", left = left, right = right }
end
function nodes.choose(test, yes, no, at)
	return { k = "conditional", test = test, yes = yes, no = no, at = at }
end

local OPPOSITE = { ["==="] = "!==", ["!=="] = "===" }
local function is_equality(one)
	return one.k == "binary" and OPPOSITE[one.op] ~= nil
		or one.k == "logical" and one.op ~= "??" and is_equality(one.left) and is_equality(one.right)
end
function nodes.negate(one)
	if one.k == "logical" and is_equality(one) then
		return { k = "logical", op = one.op == "&&" and "||" or "&&", left = nodes.negate(one.left), right = nodes.negate(one.right) }
	end
	if one.k == "binary" and OPPOSITE[one.op] then
		return nodes.binary(OPPOSITE[one.op], one.left, one.right, one.at)
	elseif one.k == "unary" and one.op == "!" and (one.value.k == "binary" or one.value.k == "unary") then
		return one.value
	end
	return { k = "unary", op = "!", value = one }
end

-- Puts all of the second list behind the first.
function nodes.add(list, more)
	for _, one in ipairs(more) do
		list[#list + 1] = one
	end
end

-- Whether a `break` in these statements ends the loop that they are in.
local function has_break(list)
	for _, one in ipairs(list) do
		if one.k == "break" or one.k == "block" and has_break(one.body)
			or one.k == "if" and (has_break(one.body) or one.orelse and has_break(one.orelse)) then
			return true
		end
	end
	return false
end

-- Whether what is written behind these statements is never reached.
function nodes.ends(list)
	local last
	for _, one in ipairs(list) do
		last = one.k ~= "comment" and one or last
	end
	if not last then
		return false
	elseif last.k == "if" then
		return last.orelse ~= nil and nodes.ends(last.body) and nodes.ends(last.orelse)
	end
	return last.k == "return" or last.k == "throw" or last.k == "break" or last.k == "continue"
		or last.k == "block" and nodes.ends(last.body) or last.k == "forever" and not has_break(last.body)
end

return nodes
