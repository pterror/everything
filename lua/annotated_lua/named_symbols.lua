-- The symbols of a codebase: every declaration with its role, type and occurrences. For programs that list or rename symbols.
--
-- named_symbols(outside, files) -> { each_file }, or nil and an error message. outside: of starting.lua. files: the paths of all Lua files, from the root of the repository
--   Needs the cache of the checker: without one, the declarations of types and fields in other files aren't found.
--   each_file(paths, visit): calls visit(file) for each path that can be parsed. `file` isn't used after `visit` returns.
--     file = { path, source, chunk, naming, is_typed, is_fixed, is_derived, symbols, unresolved }
--       is_typed: whether the types of the file are known. is_fixed: whether its names can't be changed: generated, third-party, or in `named_by_others`
--       is_derived: whether a program of ours makes it, so that it has the new names once that program writes them. Such a file is also is_fixed
--       symbols: a list of { key, name, role, type?, from, to, is_exported, occurrences }, sorted by `from`
--         key: "path:first byte" of the declaration, the same in each file that uses it. from, to: of the declaration, or nil if that is in another file
--         role: "parameter", "local", "loop variable", "function" (a local one), "module" (a local that holds a required file), "type", "field"
--         type: as an annotation writes it, or nil if it isn't known. value_type: the type of types.lua, only valid during `visit`
--         occurrences: list of the occurrences in this file, see naming.lua
--       unresolved: the occurrences of fields whose declaration isn't known, or that can be one of several. Each has `keys`, the declarations that are known
local children = require("annotated_lua.syntax").children
local describe = require("annotated_lua.describing")
local new_checker = require("annotated_lua.checker")
local new_naming = require("annotated_lua.naming")
local new_names = require("annotated_lua.names")
local repository = require("pdog.conventions")
local syntax = require("annotated_lua.syntax")
local typed = require("annotated_lua.typed")
local third_party_and_generated_files = require("annotated_lua.third_party_and_generated_files")

-- The checker keeps the types of all files that it has read, so it's replaced after this many files to limit memory use.
local FILES_PER_CHECKER = 40

local function is_fixed(path, source)
	return third_party_and_generated_files.is_third_party_path(repository, path) or third_party_and_generated_files.is_generated_source(repository, source)
		or repository.named_by_others[path] ~= nil
end

local function is_derived(path, source)
	return not repository.named_by_others[path] and not third_party_and_generated_files.is_third_party_path(repository, path)
		and third_party_and_generated_files.is_generated_source(repository, source)
end

-- roles[Id]: what each declared local is.
local function read_roles(chunk, names)
	local roles, is_require = {}, {}
	for _, required in ipairs(names.requires) do is_require[required.call] = true end
	local function visit(node)
		local node_type = node.type
		if node_type == "Local" then
			for index, id in ipairs(node.names) do
				local value = node.values[index]
				roles[id] = value and is_require[value] and "module" or value and value.type == "Function" and "function" or "local"
			end
		elseif node_type == "LocalFunction" then
			roles[node.name] = "function"
		elseif node_type == "NumericFor" then
			roles[node.var] = "loop variable"
		elseif node_type == "GenericFor" then
			for _, id in ipairs(node.vars) do roles[id] = "loop variable" end
		elseif node_type == "Function" then
			for _, id in ipairs(node.params) do roles[id] = "parameter" end
		end
		for _, field in ipairs(children[node_type]) do
			local child = node[field]
			if child and child.type then
				visit(child)
			else
				for _, element in ipairs(child or {}) do visit(element) end
			end
		end
	end
	visit(chunk)
	return roles
end

return function(outside, files)
	local find_names = new_names(repository, outside.names, files)
	local cache = outside.cache()
	if not cache then return nil, "the checker has no cache: set XDG_CACHE_HOME to a writable folder" end
	local sources = {}
	local function read(path)
		if not sources[path] then
			local source = outside.read(path)
			sources[path] = { source, outside.sha256(source) }
		end
		return sources[path][1], sources[path][2]
	end
	local parts_by_path = {}
	local function parts_of(path)
		if parts_by_path[path] == nil then
			local chunk = syntax.parse((read(path)))
			local parts = chunk and new_naming(path, chunk, (find_names(path, chunk)), { parts_of = function() end }).parts or false
			-- The node would keep the whole syntax tree in memory.
			for _, record in pairs(parts and parts.records or {}) do record.node = nil end
			parts_by_path[path] = parts
		end
		return parts_by_path[path] or nil
	end

	local check, checked_count, target, target_facts = nil, 0, nil, nil
	local failed = {}
	local function facts_of(path)
		if not check or checked_count >= FILES_PER_CHECKER or check.is_done(path) then
			check, checked_count = new_checker(repository, outside.names, files, read, false, cache, {
				wants_facts = function(checked_path) return checked_path == target end,
				take_facts = function(checked_path, facts)
					if checked_path == target then target_facts = facts end
				end,
				find_failed = function(checked_path) return failed[checked_path] end,
				keep_failed = function(checked_path, failure) failed[checked_path] = failure end,
				pause = function() end,
			}), 0
		end
		target, target_facts, checked_count = path, nil, checked_count + 1
		check(path)
		return target_facts
	end

	local function read_file(path)
		local source = read(path)
		local is_typed = typed(repository, path) == true
		local facts = is_typed and facts_of(path) or nil
		local chunk = facts and facts.chunk or syntax.parse(source)
		if not chunk then return nil end
		local names = find_names(path, chunk)
		if facts then names = { declarations = facts.declarations, requires = names.requires } end
		local naming = new_naming(path, chunk, names, { facts = facts, file_of = facts and check.file_of or function() end, parts_of = parts_of })
		local roles = read_roles(chunk, names)
		local symbols, by_key, unresolved = {}, {}, {}
		local function add(key, occurrence, role)
			local symbol = by_key[key]
			if not symbol then
				symbol = { key = key, name = occurrence.name, role = role, occurrences = {}, is_exported = false }
				by_key[key], symbols[#symbols + 1] = symbol, symbol
			end
			symbol.occurrences[#symbol.occurrences + 1] = occurrence
			return symbol
		end
		for _, occurrence in ipairs(naming.list()) do
			if occurrence.kind == "local" or occurrence.kind == "type" or occurrence.kind == "field" then
				local origins = naming.origins(occurrence)
				local keys = {}
				for index, origin in ipairs(origins) do keys[index] = origin.path .. ":" .. origin.from end
				if #keys == 1 then
					local declaration = origins[1].declaration
					local role = occurrence.kind == "local" and (declaration and roles[declaration] or "self") or occurrence.kind
					local symbol = role ~= "self" and add(keys[1], occurrence, role)
					if symbol and origins[1].path == path then
						symbol.from, symbol.to = origins[1].from, origins[1].to
						if occurrence.from == symbol.from then symbol.declaring = occurrence end
					end
				else
					occurrence.keys = keys
					unresolved[#unresolved + 1] = occurrence
				end
			end
		end
		for _, symbol in ipairs(symbols) do
			local occurrence = symbol.declaring or symbol.occurrences[1]
			local value_type = symbol.role ~= "type" and naming.type(occurrence) or nil
			symbol.value_type, symbol.type = value_type, value_type and describe(value_type) or nil
			symbol.is_exported = naming.parts.by_from[symbol.from] ~= nil
		end
		table.sort(symbols, function(a, b) return (a.from or a.occurrences[1].from) < (b.from or b.occurrences[1].from) end)
		return { path = path, source = source, chunk = chunk, naming = naming, is_typed = facts ~= nil, is_fixed = is_fixed(path, source), is_derived = is_derived(path, source), symbols = symbols, unresolved = unresolved }
	end

	return { each_file = function(paths, visit)
		for _, path in ipairs(paths) do
			local file = read_file(path)
			if file then visit(file) end
		end
		cache.finish()
	end }
end
