-- What a file that isn't in the page is for the checks of the others: a .d.ts.
--
-- declare(facts_of, path, wanted) -> text or nil if nothing is wanted, needs
--   wanted: { [name] = true }: its types that others name.
--   needs: { [path] = { [name] = true } }: types of other files that it names
local paths = require("annotated_lua.javascript.paths")
local names = require("annotated_lua.javascript.names")
local shapes = require("annotated_lua.javascript.shapes")
local new_types = require("annotated_lua.javascript.types")
local browser_types = require("annotated_lua.javascript.typescript_browser_types")

return function(facts_of, path, wanted)
	local facts = facts_of(path)
	local needs, aliases, waiting, seen = {}, {}, {}, {}
	local function want(name)
		if not seen[name] then
			seen[name] = true
			waiting[#waiting + 1] = name
		end
	end
	local writer = new_types(path, function(other, name)
		needs[other] = needs[other] or {}
		needs[other][name] = true
		aliases[other] = paths.name(other)
		return aliases[other]
	end, want)
	local lines = {}

	local sorted = {}
	for name in pairs(wanted) do
		sorted[#sorted + 1] = name
	end
	table.sort(sorted)
	for _, name in ipairs(sorted) do
		want(name)
	end
	while #waiting > 0 do
		local name = table.remove(waiting, 1)
		local type, letters = facts.declared(name), {}
		if type then
			letters, type = writer.letters(type)
		end
		local whole = name .. (#letters > 0 and "<" .. table.concat(letters, ", ") .. ">" or "")
		local own_type = browser_types.type_texts_by_file[path] and browser_types.type_texts_by_file[path][name]
		local function names_in(by_file)
			local set = {}
			for _, member in ipairs(by_file[path] and by_file[path][name] or {}) do
				set[member] = true
			end
			return set
		end
		local function member_line(field)
			local is_optional = writer.is_optional(field.text)
			local key = names.is_word(field.name) and field.name or '"' .. field.name .. '"'
			if field.is_constructor then return "\tnew " .. field.text .. ";" end
			return "\t" .. key .. (is_optional and "?" or "") .. ": " .. field.text .. ";"
		end
		-- Whether the type is of a browser object.
		local is_browser_type = browser_types.type_texts_by_file[path] ~= nil
		if own_type then
			local added, added_lines = names_in(browser_types.added_member_names_by_file), {}
			if next(added) then
				for _, field in ipairs(writer.fields(type, true)) do
					if added[field.name] then added_lines[#added_lines + 1] = member_line(field) end
				end
			end
			lines[#lines + 1] = "export type " .. whole .. " = " .. own_type .. (#letters > 0 and "<" .. table.concat(letters, ", ") .. ">" or "") .. (#added_lines > 0 and " & {\n" .. table.concat(added_lines, "\n") .. "\n}" or "") .. ";"
		elseif not type then
			lines[#lines + 1] = "export type " .. name .. " = unknown;"
		elseif type.kind == "table" and (type.class or shapes.shape(type) == "record") then
			lines[#lines + 1] = "export interface " .. whole .. " {"
			local compiled_away = names_in(browser_types.compiled_away_member_names_by_file)
			-- An object that takes `put` is indexed by numbers.
			if compiled_away.put then lines[#lines + 1] = "\t[index: number]: number;" end
			for _, field in ipairs(writer.fields(type, is_browser_type)) do
				if not compiled_away[field.name] then lines[#lines + 1] = member_line(field) end
			end
			lines[#lines + 1] = "}"
		else
			lines[#lines + 1] = "export type " .. whole .. " = " .. writer.definition(type) .. ";"
		end
	end
	local head = { "// The types of " .. path .. "." }
	local others = {}
	for other in pairs(aliases) do
		others[#others + 1] = other
	end
	table.sort(others)
	for _, other in ipairs(others) do
		head[#head + 1] = "import type * as " .. aliases[other] .. ' from "' .. paths.relative(path, other) .. '";'
	end
	return #lines > 0 and table.concat(head, "\n") .. "\n\n" .. table.concat(lines, "\n") .. "\n" or nil, needs
end
