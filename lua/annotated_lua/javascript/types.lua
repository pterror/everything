-- Types of the checker as TypeScript writes them, for JSDoc.
--
-- types(path, module_name, own?) -> writer, for the comments of one file.
--   path: of that file. module_name(path, name) -> what another file is called in it, as its type `name` is needed
--   own(name): called for each type of this file that is named, if given
--   writer.text(type) -> the type; writer.is_optional(text) -> whether it ends with "| undefined"
--   writer.value(type): the same where a value is meant, so that a text is `string` and not `"left"`
--   writer.results(func), writer.call(func, skip_self) -> what a function gives, and all of its type
--   writer.definition(type) -> what a declared type stands for, without its own name
--   writer.letters(type) -> { "T" }: the parameters of a declared type, and what it is made of them; or {} and the type
--   writer.fields(type) -> { { name, text } } of a declared type or a class, in order
--   writer.generic(names, run) -> what run gives, and the names of the type parameters that it needs. In it, types that
--     nothing is known of get such a name if they occur more than once
--   writer.long(text, first, indent) -> lines: text broken where it is too long, `first` columns after the start
local names = require("annotated_lua.javascript.names")
local shapes = require("annotated_lua.javascript.shapes")

local WIDTH = 100

local function quoted(text)
	return '"' .. text:gsub('[%c"\\]', function(char)
		return char:find('["\\]') and "\\" .. char or ("\\x%02x"):format(char:byte())
	end) .. '"'
end

return function(path, module_name, own)
	local writer = {}
	local text_of
	-- keeps_literals: "left" stays "left". parameters: { [variable] = name }. counting: how often a variable occurs
	local keeps_literals, parameters, counting = true, {}, nil

	local function name_of(type)
		local args = {}
		for index, one in ipairs(type.args or {}) do
			args[index] = text_of(one)
		end
		local name = type.name .. (type.args and "<" .. table.concat(args, ", ") .. ">" or "")
		if type.file and type.file ~= path then
			return module_name(type.file, type.name) .. "." .. name
		elseif own then
			own(type.name)
		end
		return name
	end

	-- Variables that are bound to each other stand for the same type. What is left of one after a test for nil does, too, only
	-- without that; is_tested: those of which there is such a rest. That is looked at where something is unknown otherwise.
	local plain_classes, tested_classes = setmetatable({}, { __mode = "k" }), setmetatable({}, { __mode = "k" })
	local is_tested, through_tests = setmetatable({}, { __mode = "k" }), false
	-- The T of the file that one is bound to
	local param_of = setmetatable({}, { __mode = "k" })
	local function representative(variable, through)
		local class_of = through and tested_classes or plain_classes
		if not class_of[variable] then
			local waiting = { variable }
			class_of[variable] = variable
			while #waiting > 0 do
				local one = table.remove(waiting)
				for _, bounds in ipairs({ one.lower or {}, one.upper or {} }) do
					for _, other in ipairs(bounds) do
						if through and other.kind == "split" and (other.test.kind == "nil" or other.test.kind == "truthy") then
							is_tested[one] = true
							other = other.test.kind == "nil" and other.no or other.yes
						end
						if other.kind == "param" then
							param_of[variable] = other.of or other
						elseif other.kind == "var" and not class_of[other] then
							class_of[other] = variable
							waiting[#waiting + 1] = other
						end
					end
				end
			end
		end
		return class_of[variable]
	end
	local function parameter(variable)
		local one = variable.kind == "param" and (variable.of or variable) or representative(variable, through_tests)
		one = param_of[one] or one
		if counting then
			counting[one] = (counting[one] or 0) + 1
			counting[#counting + 1] = counting[one] == 1 and one or nil
		end
		if one.kind == "param" then
			return one.name
		elseif parameters[one] then
			return parameters[one], through_tests and is_tested[variable]
		end
		-- That of a function around this one, which needed it.
		local around = parameters[representative(variable, true)]
		return around or "unknown", around and is_tested[variable]
	end

	local SHORT = { string = "text", number = "n", boolean = "on", unknown = "value" }
	local function parameter_name(text, used)
		local name = SHORT[text:match("^%w+")] or text:match("^[%w_.]*%.(%w+)") or text:match("^(%w+)") or "value"
		if text:find("=>", 1, true) then
			name = "f"
		elseif text:find("%[%]$") then
			name = "list"
		end
		name = name:sub(1, 1):lower() .. name:sub(2)
		name = names.is_free(name) and name or name .. "_"
		local one, count = name, 1
		while used[one] do
			count = count + 1
			one = name .. count
		end
		used[one] = true
		return one
	end

	function writer.is_optional(text)
		return text:find("| undefined$") ~= nil and not text:gsub("%b()", ""):gsub("%b{}", ""):find("=>", 1, true)
	end

	function writer.results(func, seen)
		if #func.results == 0 then
			return "void"
		end
		local parts = {}
		for index = 1, #func.results do
			parts[index] = text_of(func.results[index], seen)
		end
		return #parts == 1 and parts[1] or "[" .. table.concat(parts, ", ") .. "]"
	end

	function writer.call(func, skip_self, seen, result_separator)
		local texts, params, used = {}, {}, {}
		for index = skip_self and 2 or 1, #func.params do
			texts[#texts + 1] = text_of(func.params[index], seen)
		end
		local last = #texts
		while last > 0 and writer.is_optional(texts[last]) do
			last = last - 1
		end
		for index, text in ipairs(texts) do
			params[index] = parameter_name(text, used) .. (index > last and "?" or "") .. ": " .. text
		end
		return "(" .. table.concat(params, ", ") .. ")" .. (result_separator or " => ") .. writer.results(func, seen)
	end

	local function in_union(text)
		return text:find("=>", 1, true) and not text:find("^%b()$") and "(" .. text .. ")" or text
	end

	local function table_text(type, seen)
		-- The checker calls one without a name "record".
		if type.name and type.name ~= "record" and (type.declared or type.class) then
			return name_of(type)
		elseif type.bound then
			return table_text(type.bound, seen)
		elseif seen[type] then
			return "unknown"
		end
		seen[type] = true
		local shape, text = shapes.shape(type), nil
		local function entry(one)
			return text_of(one.get or one.value or one.set or one.definition and one.definition.scheme or { kind = "top" }, seen)
		end
		if shape == "list" and not type.index then
			-- { Number, Number }: always as many.
			local items = {}
			for index, one in ipairs(type.fields) do
				items[index] = entry(one)
			end
			text = "[" .. table.concat(items, ", ") .. "]"
		elseif shape == "list" then
			-- A list has no gaps, whatever the checker knows of reading at any place.
			local item = entry(type.index.value)
			item = writer.is_optional(item) and item:gsub(" | undefined$", "") or item
			text = (item:find("[ |]") and "(" .. item .. ")" or item) .. "[]"
		elseif shape == "map" then
			-- Nothing is ever found under nil.
			local key = entry(type.index.key):gsub(" | undefined$", ""):gsub("^undefined$", "unknown")
			text = "Map<" .. key .. ", " .. entry(type.index.value) .. ">"
		elseif shape == "set" then
			text = "Set<" .. entry(type.index.key) .. ">"
		else
			local keys, parts = {}, {}
			for key in pairs(type.fields) do
				-- One with a number as its key is refused in expressions.lua.
				keys[#keys + 1] = not tonumber(key) and key or nil
			end
			table.sort(keys)
			for index, key in ipairs(keys) do
				local value = entry(type.fields[key])
				parts[index] = names.field(key) .. (writer.is_optional(value) and "?" or "") .. ": " .. value
			end
			text = #parts > 0 and "{ " .. table.concat(parts, ", ") .. " }" or "{}"
		end
		seen[type] = nil
		return text
	end

	function text_of(type, seen)
		seen = seen or {}
		if type.kind == "union" and type.name then
			-- One with a name, or Optional of one.
			local base = type.base or type
			return name_of(base) .. (type.base and " | undefined" or "")
		end
		local list, any, empty = shapes.members(type)
		local has, parts, is_optional = {}, {}, false
		for _, one in ipairs(list) do
			if one.kind == "prim" then
				has[one.plain or one.name] = true
			elseif one.kind == "literal" and one.base.name == "Boolean" then
				has[one.value] = true
			end
		end
		has.Boolean = has.Boolean or has[true] and has[false]
		local function add(text)
			if not has[text] then
				has[text] = true
				parts[#parts + 1] = text
			end
		end
		for _, one in ipairs(list) do
			if one.kind == "nil" then
				is_optional = true
			elseif one.kind == "prim" then
				-- A member is a symbol in JavaScript (expressions.lua).
				add(one.name == "InterfaceMember" and "symbol" or (one.plain or one.name):lower())
			elseif one.kind == "literal" and one.base.name == "Boolean" then
				add(has.Boolean and "boolean" or tostring(one.value))
			elseif one.kind == "literal" then
				add((has.String or not keeps_literals) and "string" or quoted(one.value))
			elseif one.kind == "function" then
				add(writer.call(one, false, seen))
			else
				add(table_text(one, seen))
			end
		end
		if any then
			local name, can_miss = parameter(any)
			if name == "unknown" then
				return name
			end
			add(name)
			is_optional = is_optional or can_miss
		end
		if empty and #list == 1 and not any and parameter(empty) ~= "unknown" then
			-- What a function that is handed over gives, where that may be missing.
			add(parameter(empty))
		end
		-- What is read of a parameter's table and what is put into it are two demands on the same one.
		local key, value = (parts[1] or ""):match("^Map<(%a+), (%a+)>$")
		local other_key, other_value = (parts[2] or ""):match("^Map<(%a+), (%a+)>$")
		if #parts == 2 and key and other_key and (key == "unknown" or other_key == "unknown") then
			parts = { "Map<" .. (key == "unknown" and other_key or key) .. ", " .. (value == other_value and value or "unknown") .. ">" }
		end
		-- Whichever of several maps it is, their keys are the same.
		local shared = #parts > 2 and parts[1]:match("^Map<(%a+), ")
		for _, one in ipairs(shared and parts or {}) do
			shared = shared and one:sub(1, #shared + 6) == "Map<" .. shared .. ", " and shared
		end
		if shared then
			parts = { "Map<" .. shared .. ", unknown>" }
		end
		if #parts > 1 or is_optional then
			for index, text in ipairs(parts) do
				parts[index] = in_union(text)
			end
		end
		if is_optional then
			parts[#parts + 1] = "undefined"
		end
		return #parts > 0 and table.concat(parts, " | ") or "never"
	end

	function writer.text(type)
		return text_of(type)
	end
	function writer.value(type)
		local outer = keeps_literals
		keeps_literals = false
		local text = text_of(type)
		keeps_literals = outer
		return text
	end

	function writer.letters(type)
		local list = {}
		for index, param in ipairs(type.kind == "constructor" and type.params or {}) do
			list[index] = param.name
		end
		return list, type.kind == "constructor" and type.body or type
	end

	-- What a declared type stands for, without its own name.
	function writer.definition(type)
		-- Also one that stands for another generic one, such as A(D) = B(D, A(D)): TypeScript rejects `type A<D> = B<D, A<D>>` as circular, but accepts
		-- the cases of B written out.
		if type.kind == "union" and type.name and not type.base then
			local parts = {}
			for index, one in ipairs(type.members) do
				parts[index] = in_union(text_of(one))
			end
			return table.concat(parts, " | ")
		elseif type.kind == "table" then
			return table_text({ kind = "table", fields = type.fields, index = type.index, shape = shapes.shape(type) }, {})
		end
		return text_of(type)
	end

	-- has_constructors: the type is of a browser object, whose `new` the compiler writes as the operator. The text of such a field is then the
	-- signature after "new ", and is_constructor is true.
	function writer.fields(type, has_constructors)
		local list = {}
		local function add(key, entry, is_method)
			local got = entry.get or entry.value or entry.definition and entry.definition.scheme
			local text
			local is_constructor = has_constructors and key == "new"
			if entry.tag then
				text = quoted(entry.tag)
			elseif is_method or entry.is_method or is_constructor then
				for _, one in ipairs(shapes.members(got)) do
					if one.kind == "function" then text = writer.call(one, not is_constructor, nil, is_constructor and ": " or nil) end
				end
			end
			list[#list + 1] = { name = type.order and key or names.field(tostring(key)), text = text or text_of(got), is_method = is_method, is_constructor = is_constructor }
		end
		if type.order and not type.class then
			for _, key in ipairs(type.order) do
				add(key, type.fields[key])
			end
			return list
		end
		for _, entries in ipairs({ type.fields, type.class and type.class.fields or {} }) do
			local keys = {}
			for key in pairs(entries) do
				keys[#keys + 1] = key
			end
			table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
			for _, key in ipairs(keys) do
				if entries == type.fields or not type.fields[key] then
					add(key, entries[key], entries ~= type.fields)
				end
			end
		end
		return list
	end

	local function generic_once(taken, run)
		local outer, outer_counting = parameters, counting
		counting = {}
		run()
		local counts = counting
		counting, parameters = outer_counting, setmetatable({}, { __index = outer })
		local list, letters = {}, { "T", "U", "V", "W", "X", "Y", "Z" }
		local is_taken = setmetatable({}, { __index = function(_, name) return taken[name] or outer[name] end })
		-- Those that the file has names for come first. Inside of their function they keep them.
		for _, variable in ipairs(counts) do
			if variable.kind == "param" then
				is_taken[variable.name] = true
				if not outer[variable] then
					parameters[variable], parameters[variable.name] = variable.name, true
					list[#list + 1] = variable.name
				end
			end
		end
		for _, variable in ipairs(counts) do
			if variable.kind ~= "param" and counts[variable] > 1 and not outer[variable] and #letters > 0 then
				local letter
				repeat
					letter = table.remove(letters, 1)
				until not letter or not is_taken[letter]
				parameters[variable] = letter
				list[#list + 1] = letter
			end
		end
		return run(), list, function() parameters = outer end
	end
	local function has_unknown(lines)
		for _, line in ipairs(lines) do
			-- The second item is a binding, whose name comes later.
			local text = type(line) == "table" and line[1] or line
			if text:find("%f[%w_]unknown%f[^%w_]") then
				return true
			end
		end
		return false
	end
	function writer.generic(taken, run)
		local outer_through = through_tests
		through_tests = false
		local lines, list, done = generic_once(taken, run)
		if has_unknown(lines) then
			done()
			through_tests = true
			local others, other_list, other_done = generic_once(taken, run)
			if has_unknown(others) then
				other_done()
				through_tests = false
				lines, list, done = generic_once(taken, run)
			else
				lines, list, done = others, other_list, other_done
			end
		end
		return lines, list, function()
			done()
			through_tests = outer_through
		end
	end

	-- Breaks at the "|" or "," that aren't in any parentheses, or in the first ones that are around all of it.
	function writer.long(text, first)
		if first + #text <= WIDTH then
			return { text }
		end
		local function cut(inner, separator)
			local parts, depth, from = {}, 0, 1
			for at = 1, #inner do
				local char = inner:sub(at, at)
				if char:find("[%(%[{<]") then
					depth = depth + 1
				elseif char:find("[%)%]}]") or char == ">" and inner:sub(at - 1, at - 1) ~= "=" then
					depth = depth - 1
				elseif char == separator and depth == 0 then
					parts[#parts + 1] = inner:sub(from, at - 1):match("^%s*(.-)%s*$")
					from = at + 1
				end
			end
			parts[#parts + 1] = inner:sub(from):match("^%s*(.-)%s*$")
			return parts
		end
		local lines = {}
		-- What stands behind a => belongs to that function.
		local is_function = text:gsub("%b()", ""):gsub("%b{}", ""):find("=>", 1, true)
		local cases = is_function and {} or cut(text, "|")
		if #cases > 1 then
			lines[1] = "("
			for _, one in ipairs(cases) do
				lines[#lines + 1] = "  | " .. one
			end
			lines[#lines + 1] = ")"
			return lines
		end
		local open, inner, rest = text:match("^([%(%[{])(.*)([%)%]}].-)$")
		if not open then
			return { text }
		end
		-- The parentheses that the text starts with, not the last ones in it.
		local whole = text:match("^%b()") or text:match("^%b{}") or text:match("^%b[]")
		inner, rest = whole:sub(2, -2), whole:sub(-1) .. text:sub(#whole + 1)
		lines[1] = open
		local parts = cut(inner, ",")
		for index, one in ipairs(parts) do
			lines[#lines + 1] = "  " .. one .. (index < #parts and "," or "")
		end
		lines[#lines + 1] = rest
		return #parts > 1 and lines or { text }
	end

	writer.name = name_of
	return writer
end
