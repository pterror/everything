-- corpus_test.lua <seed> <mutants> <file>...: compares the parser with LuaJIT on the files, on random edits of them,
-- and on them with annotations put in. Prints the sources where they differ.
local outside = ...
local syntax = require("annotated_lua.syntax")
local visit_child_syntax_nodes = require("annotated_lua.visit_child_syntax_nodes")
local tree = require("annotated_lua.tests.tree")
local compare = require("annotated_lua.tests.compare")(outside)
local kind_names = syntax.kind_names
local random = outside.random(tonumber(outside.arguments[1]))

local files, small = {}, {}
for index = 3, #outside.arguments do
	local source = outside.read(outside.arguments[index])
	local accepted, chunk = compare.verdict(outside.arguments[index], source)
	if accepted then
		compare.code(outside.arguments[index], source, chunk)
		local parts = {}
		for token = 1, #chunk.kinds - 1 do
			parts[token] = source:sub(chunk.ends[token - 1] + 1, chunk.ends[token])
		end
		local file = { name = outside.arguments[index], source = source, chunk = chunk, parts = parts }
		files[#files + 1] = file
		-- An edit may not make an annotation, which only the parser would read, so there can be none to begin with.
		if #source < 8000 and not source:find("--:", 1, true) then
			small[#small + 1] = file
		end
	else
		compare.report(outside.arguments[index], "not accepted")
	end
end
outside.print(("%d files, %d failures"):format(#files, compare.failures))

-- Code to put into a file, so that edits reach the syntax the files do not use.
local pieces = {}
for piece in ([[? : ?. ?? && || ! != ~ & | << >> ~>> -> |x| () (a) {} [1] .b :m() = += ..= ~= == , ; ... break continue return
	goto const local function end do then else elseif until while repeat for if in nil not and or :: ::a:: ::b:: 1 0x1p4
	1_0LL 0b12 1e 3i 'a' "\x4" "\u{41}" [[s]=] [=[ --[[c]=] --x # - * / % ^ @ $ \ ' " { } ( ) [ ]
	a b self]]):gmatch("%S+") do
	pieces[#pieces + 1] = piece
end
for _, piece in ipairs({
	"\n", "\r", "\n#7\n", "\n# 1 \"f\"\n", " goto a ", " goto b ", " const x = 1 ", " const self = 1 ", " local a, b = 1 ",
	" do ", " end ", " do goto a end ", " repeat local a until a ", " if a then continue end ", " if a then break end ",
	" x -> x ", " |a, ...| -> ", "(a ? b : c)", "?.(1)", "?.[1]", "?.b", ":m?.(1)", "\n(a)()", " a += 1 ", " a, b = b, a ",
}) do
	pieces[#pieces + 1] = piece
end

local function mutate(parts)
	local copy = {}
	for index = 1, #parts do
		copy[index] = parts[index]
	end
	for _ = 1, random(3) do
		local place, other, edit = random(#copy), random(#copy), random(8)
		while copy[place]:find("^%s*$") and random(4) > 1 do
			place = random(#copy)
		end
		if edit == 1 then
			copy[place] = ""
		elseif edit == 2 then
			copy[place] = copy[place] .. " " .. copy[place]
		elseif edit == 3 then
			copy[place] = " " .. copy[other] .. " "
		elseif edit == 4 then
			copy[place], copy[other] = copy[other], copy[place]
		elseif edit == 5 then
			copy[place] = pieces[random(#pieces)]
		elseif edit == 6 or edit == 7 then
			copy[place] = copy[place] .. " " .. pieces[random(#pieces)] .. " "
		else
			local text = copy[place]
			local at = random(0, #text)
			copy[place] = text:sub(1, at) .. string.char(random(0, 255)) .. text:sub(at + random(1, 2))
		end
	end
	return table.concat(copy)
end

local mutants, valid = tonumber(outside.arguments[2]), 0
for index = 1, mutants do
	local file = small[random(#small)]
	local source
	repeat
		source = mutate(file.parts)
	until not source:find("--:", 1, true) -- which would be an annotation, and only for the parser
	local accepted, chunk = compare.verdict("edit " .. index .. " of " .. file.name, source, file.source)
	if accepted then
		valid = valid + 1
		compare.code("edit " .. index .. " of " .. file.name, source, chunk, file.source)
	end
end
outside.print(("%d random edits, %d of them valid, %d over a limit of the bytecode, %d failures"):format(
	mutants, valid, compare.code_limits, compare.failures))

-- An annotation is a comment to LuaJIT. Before a statement one must be accepted wherever LuaJIT accepts the comment,
-- with the same tree for the code around it. Between any other tokens it must be refused.
local annotation = "\n--: const zz = 1 local T = zz goto q\n--:  ::q:: T.x = ...\n--: --: local yy = zz\n"
local function count_types(chunk)
	local counts = {}
	local function visit(node)
		counts[node.type] = (counts[node.type] or 0) + 1
	end
	for _, statement in ipairs(chunk.body) do
		visit(statement)
		tree.each(statement, visit)
	end
	return counts
end
local before, inside = 0, 0
for index = 1, mutants / 10 do
	local file = small[random(#small)]
	local source, chunk = file.source, file.chunk
	-- At these bytes, and only at these, an annotation may stand: before a statement and at the end of a block.
	local allowed, in_vararg = {}, {}
	local function visit_block(statements, vararg)
		for _, statement in ipairs(statements) do
			allowed[statement.from], in_vararg[statement.from] = true, vararg
		end
	end
	local function visit(node, vararg)
		if node.type == "Function" then
			vararg = node.vararg
		end
		if node.body and not (node.arrow and node.body[1] and node.body[1].type == "Return") then
			visit_block(node.body, vararg)
		end
		if node.orelse then
			visit_block(node.orelse, vararg)
		end
		visit_child_syntax_nodes(node, function(child) visit(child, vararg) end)
	end
	visit(chunk, true)
	local starts = {}
	for from in pairs(allowed) do
		if in_vararg[from] then
			starts[#starts + 1] = from
		end
	end
	table.sort(starts)
	if #starts > 0 then
		local from = starts[random(#starts)]
		local changed = source:sub(1, from - 1) .. annotation .. source:sub(from)
		local accepted, with = compare.verdict("annotation in " .. file.name .. " at " .. from, changed, source)
		if accepted then
			before = before + 1
			compare.code("annotation in " .. file.name .. " at " .. from, changed, with, source)
			local old, new = count_types(chunk), count_types(with)
			if new.Annotation ~= 2 or new.Function ~= old.Function or new.Local ~= (old.Local or 0) + 3 then
				compare.report(file.name, "annotation at " .. from .. " is not in the tree", changed, source)
			end
		end
	end
	local token = random(#chunk.kinds - 1)
	local from = chunk.ends[token - 1] + 1
	local previous, next = token - 1, token
	local function is_between(place)
		local name = kind_names[chunk.kinds[place]]
		return name == "whitespace" or name == "comment" or name == "long_comment"
	end
	while previous > 0 and is_between(previous) do
		previous = previous - 1
	end
	while is_between(next) do
		next = next + 1
	end
	local closes = { ["end"] = true, ["else"] = true, ["elseif"] = true, ["until"] = true, end_of_source = true }
	local next_name = kind_names[chunk.kinds[next]]
	if previous > 0 and kind_names[chunk.kinds[token]] ~= "comment" and next == token and next_name ~= ";"
		and not closes[next_name] and not allowed[from] then
		local changed = source:sub(1, from - 1) .. "\n--: f()\n" .. source:sub(from)
		if syntax.parse(changed) then
			compare.report(file.name, "annotation accepted inside a statement at " .. from, changed, source)
		end
		inside = inside + 1
	end
end
outside.print(("%d annotations before a statement, %d in the middle of one, %d failures"):format(before, inside, compare.failures))
return compare.failures == 0
