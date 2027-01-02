-- one.lua <directory> <file>: puts a module of a page and all that it imports into one file, in the place of the first. What
-- lua/annotated_lua/page.lua has written lies in the directory. Puts out that file and its source map as to_js.lua does.
--
-- Each module becomes a function that is called once, after those that it imports, and what it exports is what that gives. That's the
-- same as long as nobody writes to what it exports and no two import each other. It knows the forms that we write, each on a line of
-- its own that begins with "import" or "export"; what else begins with these is refused, also inside of a text over several lines.
-- Comments go, if nothing follows them in their line, but no line does: so the source maps are right.
-- may_differ?(): told when it fails for another reason than what it read, so that nobody takes the failure for what follows from that.
local outside = ...

local NAME = "[%a_][%w_$]*"
-- After these, a "/" begins a regular expression. After a name it is one only if that is a word that can't be divided.
local BEFORE_PATTERN = "[(,=:%[!&|?{};+%-*%%~^<>]"
local WORDS = { ["return"] = true, ["typeof"] = true, ["case"] = true, ["in"] = true, ["of"] = true, ["delete"] = true, ["void"] = true, ["throw"] = true,
	["new"] = true, ["else"] = true, ["await"] = true, ["yield"] = true }

-- Ends it with what is wrong in what it read. Any other error is one of this program.
local function refuse(message) error({ message }, 0) end

-- Without comments that end their line.
local function without_comments(text)
	local out, at, from, last = {}, 1, 1, ""
	-- For each open "{": whether it began a value inside of a text in backticks.
	local open = {}
	local function to_end_of_text()
		while true do
			local i = text:find("[`\\$]", at) or refuse("a text without an end")
			local char = text:sub(i, i)
			if char == "\\" then at = i + 2
			elseif char == "`" then
				at, last = i + 1, "`"
				return
			elseif text:sub(i + 1, i + 1) == "{" then
				open[#open + 1], at, last = true, i + 2, "{"
				return
			else at = i + 1 end
		end
	end
	while true do
		local i = text:find("[^%s]", at)
		if not i then break end
		local char, two = text:sub(i, i), text:sub(i, i + 1)
		if two == "//" or two == "/*" then
			local stop = two == "//" and (text:find("\n", i, true) or #text + 1) - 1 or select(2, text:find("*/", i + 2, true)) or refuse("a comment without an end")
			local rest = text:match("^[ \t]*()\n", stop + 1) or stop == #text and stop + 1
			if rest then
				out[#out + 1] = text:sub(from, i - 1):gsub("[ \t]+$", "")
				out[#out + 1] = text:sub(i, stop):gsub("[^\n]", "")
				from = rest
			end
			at = stop + 1
		elseif char == '"' or char == "'" then
			at = i + 1
			while text:sub(at, at) ~= char do
				if text:find("^[\n\r]", at) or at > #text then refuse("a text without an end") end
				at = at + (text:sub(at, at) == "\\" and 2 or 1)
			end
			at, last = at + 1, char
		elseif char == "`" then
			at = i + 1
			to_end_of_text()
		elseif char == "/" and (last == "" or last:find("^" .. BEFORE_PATTERN .. "$") or WORDS[last]) then
			at = i + 1
			local in_class = false
			while in_class or text:sub(at, at) ~= "/" do
				local one = text:sub(at, at)
				if one == "\n" or one == "" then refuse("a regular expression without an end") end
				if one == "[" then in_class = true elseif one == "]" then in_class = false end
				at = at + (one == "\\" and 2 or 1)
			end
			at, last = at + 1, "/"
		elseif char:find("[%w_$\128-\255]") then
			last = text:match("^[%w_$\128-\255]+", i)
			at = i + #last
		else
			at, last = i + 1, char
			if char == "{" then open[#open + 1] = false
			elseif char == "}" and table.remove(open) then to_end_of_text() end
		end
	end
	return table.concat(out) .. text:sub(from)
end

local function joined(directory, file)
	local out, sections, done, names, count, line = {}, {}, {}, {}, 0, 0
	local function add(text)
		out[#out + 1] = text .. "\n"
		line = line + select(2, text:gsub("\n", "")) + 1
	end

	local function module_of(path, needed_by)
		if names[path] then return names[path] end
		if done[path] then refuse(path .. " and " .. needed_by .. " import each other") end
		done[path] = true
		local text = outside.read(directory .. "/" .. path)
		local function unknown(what) refuse(path .. ": one.lua doesn't know " .. what) end
		if text:find("import%.meta") then unknown("import.meta") end
		if text:find("%$m%d") then unknown("names like its own, $m1") end
		text = without_comments(text)
		local has_map, map = pcall(outside.read, directory .. "/" .. path .. ".map")
		local exports, body = {}, {}
		local function export(name, as) exports[#exports + 1] = as == name and name or as .. ": " .. name end
		for one in (text:gsub("%s*$", "") .. "\n"):gmatch("(.-)\n") do
			local rest = one:match("^import (.*)$")
			if rest then
				local what, from = rest:match('^(.*) from "(%.[^"]*)";$')
				if not what then unknown(one) end
				local parts = {}
				for part in (path:gsub("[^/]*$", "") .. from):gmatch("[^/]+") do
					if part == ".." and #parts > 0 then parts[#parts] = nil elseif part ~= "." then parts[#parts + 1] = part end
				end
				local module, all, some = module_of(table.concat(parts, "/"), path), what:match("^%* as (" .. NAME .. ")$"), what:match("^{ (.*) }$")
				if all then one = "const " .. all .. " = " .. module .. ";"
				elseif some then one = "const { " .. some:gsub(" as ", ": ") .. " } = " .. module .. ";"
				elseif what:find("^" .. NAME .. "$") then one = "const { default: " .. what .. " } = " .. module .. ";"
				else unknown(one) end
			elseif one:find("^export[^%w_$]") then
				rest = one:sub(8)
				local list, default = rest:match("^{ ?(.-) ?};$"), rest:match("^default (.*)$")
				local declared = default or rest
				local name = declared:match("^function (" .. NAME .. ")") or declared:match("^async function (" .. NAME .. ")")
					or declared:match("^class (" .. NAME .. ")") or not default and declared:match("^const (" .. NAME .. ")")
				if list then
					for part in list:gmatch("[^,]+") do
						local own, as = part:match("^%s*(%S+) as (%S+)%s*$")
						own = own or part:match("^%s*(%S+)%s*$")
						export(own, as or own)
					end
					one = ""
				elseif name then
					export(name, default and "default" or name)
					-- Spaces where the words before it were, as the source map counts columns.
					one = (has_map and (" "):rep(#one - #declared) or "") .. declared
				elseif default and not default:find("^a?s?y?n?c? ?function%W") and not default:find("^class%W") then
					export("$default", "default")
					one = "const $default = " .. default
				else unknown(one) end
			elseif one:find("^import%W") then unknown(one) end
			body[#body + 1] = one
		end
		count = count + 1
		names[path] = "$m" .. count
		add("// " .. path)
		add("const " .. names[path] .. " = (() => {")
		if has_map then
			-- As they lie in one directory now.
			map = map:gsub('"sources":%["[./]*', '"sources":["', 1):gsub("%s+$", "")
			sections[#sections + 1] = ('{"offset":{"line":%d,"column":0},"map":%s}'):format(line, map)
		end
		add(table.concat(body, "\n"))
		add("return { " .. table.concat(exports, ", ") .. " };")
		add("})();")
		return names[path]
	end
	module_of(file, file)
	return table.concat(out), '{"version":3,"file":"' .. file:match("[^/]*$") .. '","sections":[' .. table.concat(sections, ",") .. "]}"
end

local ok, text, map = pcall(joined, outside.arguments[1], outside.arguments[2])
if not ok then
	if type(text) ~= "table" and outside.may_differ then outside.may_differ() end
	outside.print_error(type(text) == "table" and text[1] or tostring(text))
	return false
end
local file = outside.arguments[2]
outside.output(file, text .. "//# sourceMappingURL=" .. file:match("[^/]*$") .. ".map")
outside.output(file .. ".map", map)
return true
