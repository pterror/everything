-- rename.lua [--write] [--rules] [--list <file>] [--to-read] [--settled] [<folder or file>...]: renames symbols in all files that use them. Comments and strings aren't changed.
--   --rules: renames locals and parameters in the given folders and files by the rules of lua/pdog/naming_rules.lua. Prints how many names each rule renames, which are refused, and which are left
--   --list: a file with one symbol per line: `path:line old new`, with the line of the declaration. `old#2` is the second symbol of that name in the line.
--     Fields and types are renamed in all files of the repository. "#" starts a comment
--     A use of a field whose type isn't known, as in files without types, isn't renamed: it's printed as "look at" and has to be checked by hand
--   --to-read: also prints every vague name that no rule applies to, as a line for --list with "?" as the new name and the type as a comment
--   --settled: also prints every rename by a rule, as a line for --list
--   --write: writes the files, and updates the lists in data/conventions. Without it, nothing is written
-- The list takes precedence over the rules. A symbol is only renamed if name resolution stays the same (renaming.lua), and a field only if it can be renamed in all files.
-- Files that our programs make are renamed along. The ones made from annotations get the new names from there, so run their generators after --write, such as
--   lua/web/codecs_from_annotations/write_codecs.lua. For the others it prints which names a generator has to write from now on: change them there, and run it. Then run all.lua --check.
-- The standard input lists all Lua files of the repository, each followed by a zero byte. All paths are from its root, which is the current directory.
local outside = ...
local write_changes_over_unchanged_files = require("annotated_lua.saving_over_unchanged_files").write_changes_over_unchanged_files
local declared = require("annotated_lua.declared")
local derived_names = require("annotated_lua.derived_names")
local named_symbols = require("annotated_lua.named_symbols")
local new_checker = require("annotated_lua.checker")
local new_names_checker = require("annotated_lua.names")
local new_renaming = require("annotated_lua.renaming")
local naming_rules = require("pdog.naming_rules")
local repository = require("pdog.conventions")
local source_file = require("annotated_lua.source_file")
local symbol_facts = require("annotated_lua.symbol_facts")
local syntax = require("annotated_lua.syntax")
local source_edits = outside.library("text.source_edits")

local files, places, list_path, uses_rules, is_writing, shows_left, shows_settled = {}, {}, nil, false, false, false, false
for path in outside.input():gmatch("[^%z]+") do
	if path:find("%.lua$") then files[#files + 1] = path end
end
local arguments = outside.arguments
local argument_index = 1
while arguments[argument_index] do
	local argument = arguments[argument_index]
	if argument == "--write" then is_writing = true
	elseif argument == "--rules" then uses_rules = true
	elseif argument == "--to-read" then shows_left = true
	elseif argument == "--settled" then shows_settled = true
	elseif argument == "--list" then
		argument_index = argument_index + 1
		list_path = arguments[argument_index]
	else places[#places + 1] = argument end
	argument_index = argument_index + 1
end

local function is_in_places(path)
	for _, place in ipairs(places) do
		if path == place or path:sub(1, #place + 1) == place .. "/" or place:sub(-1) == "/" and path:sub(1, #place) == place then return true end
	end
	return false
end
local function line_of(source, from) return tonumber(tostring(source_file.place(source, from)):match("^%d+")) end

-- requested["path:line name"] = { new_name, is_found }
local requested, requested_paths, failures = {}, {}, 0
local function report(message)
	failures = failures + 1
	outside.print_error(message)
end
for line in (list_path and outside.read(list_path) or ""):gmatch("[^\n]+") do
	line = line:gsub("%s*#%s.*$", ""):gsub("^#.*$", "")
	if line:find("%S") then
		local path, number, old_name, new_name = line:match("^(%S+):(%d+)%s+(%S+)%s+(%S+)%s*$")
		if not path then
			report("this line isn't `path:line old new`: " .. line)
		else
			local key = path .. ":" .. number .. " " .. old_name
			if requested[key] then report("this symbol is in the list twice: " .. line) end
			requested[key], requested_paths[path] = { new_name = new_name, line = line }, true
		end
	end
end

-- First pass: assign the new names.
local symbols, symbols_error_message = named_symbols(outside, files)
if not symbols then
	outside.print_error(symbols_error_message)
	return false
end
local new_names, rule_of, counts, left_count, left_uses, settled_uses = {}, {}, {}, {}, 0, 0
local names_by_key, exported_names, vague_total, correct_count = {}, {}, 0, 0
local chosen_paths = {}
for _, path in ipairs(files) do
	if requested_paths[path] or uses_rules and is_in_places(path) then chosen_paths[#chosen_paths + 1] = path end
end
for path in pairs(requested_paths) do
	local is_known = false
	for _, other in ipairs(files) do is_known = is_known or other == path end
	if not is_known then report(path .. " isn't among the files") end
end
local left_lines = {}
symbols.each_file(chosen_paths, function(file)
	if file.is_fixed then return end
	local facts_of = symbol_facts(file)
	local ordinals = {}
	for _, symbol in ipairs(file.symbols) do
		if symbol.from and symbol.role ~= "module" or symbol.role == "module" and symbol.declaring then
			local line = line_of(file.source, symbol.from)
			local place = file.path .. ":" .. line .. " " .. symbol.name
			ordinals[place] = (ordinals[place] or 0) + 1
			local request = requested[place .. "#" .. ordinals[place]] or ordinals[place] == 1 and requested[place]
			local is_vague = naming_rules.vague_names[symbol.name] and symbol.role ~= "type" and symbol.role ~= "field" and symbol.role ~= "module"
			if request then
				request.is_found, new_names[symbol.key] = true, request.new_name
			elseif uses_rules and is_in_places(file.path) and is_vague then
				vague_total = vague_total + 1
				local facts, is_correct = facts_of(symbol), false
				for _, rule in ipairs(naming_rules.rules) do
					local new_name = rule.name_for(facts)
					if new_name then
						is_correct = new_name == symbol.name
						if not is_correct then new_names[symbol.key], rule_of[symbol.key] = new_name, rule.rule_id end
						break
					end
				end
				if is_correct then
					correct_count = correct_count + 1
				elseif not new_names[symbol.key] then
					left_count[symbol.name] = (left_count[symbol.name] or 0) + 1
					left_uses = left_uses + #symbol.occurrences
					left_lines[#left_lines + 1] = place .. (ordinals[place] > 1 and "#" .. ordinals[place] or "") .. " ?  # " .. symbol.role .. ", " .. (symbol.type or "?")
				end
			end
			if new_names[symbol.key] then
				names_by_key[symbol.key] = { name = symbol.name, path = file.path, from = symbol.from, line = line, use_count = #symbol.occurrences, place = place .. (ordinals[place] > 1 and "#" .. ordinals[place] or "") }
				if symbol.role == "field" or symbol.role == "type" then exported_names[symbol.name] = true end
			end
		end
	end
end)
for _, request in pairs(requested) do
	if not request.is_found then report("no such declaration: " .. request.line) end
end

local derived = derived_names(outside, files, new_names)
local derived_keys = {}
for key, copy in pairs(derived) do
	new_names[key], names_by_key[key], exported_names[copy.name] = copy.new_name, { name = copy.name, path = copy.path, from = copy.from, use_count = 0, is_derived = true }, true
	derived_keys[copy.original_key] = derived_keys[copy.original_key] or {}
	table.insert(derived_keys[copy.original_key], key)
end
-- names_to_generate[program]["old new"]: what a program of ours has to write, other than those that read annotations
local names_to_generate = {}

-- Second pass: rename in all files that use the symbols. If a field is refused in one file, it must not be renamed in any, so the pass is repeated without it.
local renaming = new_renaming(outside, repository.provided.globals)
local changed, refusals, refused_keys
repeat
	changed, refusals, refused_keys = {}, {}, {}
	local used_paths, is_chosen = {}, {}
	local unknown_places = {}
	names_to_generate = {}
	for key in pairs(new_names) do is_chosen[names_by_key[key].path] = true end
	for _, path in ipairs(files) do
		local is_wanted = is_chosen[path]
		if not is_wanted and next(exported_names) then
			local source = outside.read(path)
			for name in pairs(exported_names) do is_wanted = is_wanted or source:find(name, 1, true) ~= nil end
		end
		if is_wanted then used_paths[#used_paths + 1] = path end
	end
	symbols.each_file(used_paths, function(file)
		local result = renaming.edits_of(file, new_names)
		for _, refusal in ipairs(result.refusals) do
			refusal.path, refusal.line = file.path, line_of(file.source, refusal.from)
			if refusal.other_key then
				local other_path, other_from = refusal.other_key:match("^(.*):(%d+)$")
				refusal.reason = ("%s: %s:%d"):format(refusal.reason, other_path, line_of(outside.read(other_path), tonumber(other_from)))
			end
			refusals[#refusals + 1] = refusal
			if refusal.is_field then refused_keys[refusal.key] = refusal end
		end
		for _, occurrence in ipairs(file.unresolved) do
			if #occurrence.keys == 0 and exported_names[occurrence.name] then
				unknown_places[#unknown_places + 1] = { path = file.path, line = line_of(file.source, occurrence.from), name = occurrence.name, reason = "a field of this name, and its type isn't known" }
			end
		end
		for _, symbol in ipairs(file.symbols) do
			if symbol.role == "field" and exported_names[symbol.name] then
				if not new_names[symbol.key] and symbol.declaring and symbol.declaring.above.type == "Item" and not symbol.declaring.in_annotation then
					unknown_places[#unknown_places + 1] = { path = file.path, line = line_of(file.source, symbol.from), name = symbol.name, reason = "a field of this name in a table without a declared type" }
				end
			end
		end
		local program = result.count > 0 and file.is_derived and file.source:match("^[^\n]*by (lua/[%w_/]+%.lua)")
		if program and not program:find("from_annotations/", 1, true) then
			names_to_generate[program] = names_to_generate[program] or {}
			for _, symbol in ipairs(file.symbols) do
				if new_names[symbol.key] and new_names[symbol.key] ~= symbol.name then names_to_generate[program][symbol.name .. " " .. new_names[symbol.key]] = true end
			end
		end
		if result.count > 0 then changed[#changed + 1] = { path = file.path, before = file.source, after = result.source, count = result.count } end
	end)
	for key, refusal in pairs(refused_keys) do
		report(("%s:%d: '%s' stays in all files: %s"):format(refusal.path, refusal.line, refusal.name, refusal.reason))
		new_names[key] = nil
		-- A type and its copies in made files keep or change a name together.
		local original_key = derived[key] and derived[key].original_key or key
		new_names[original_key] = nil
		for _, copy_key in ipairs(derived_keys[original_key] or {}) do new_names[copy_key] = nil end
	end
	if not next(refused_keys) then
		for _, place in ipairs(unknown_places) do outside.print(("%s:%d: look at '%s': %s"):format(place.path, place.line, place.name, place.reason)) end
	end
until not next(refused_keys)
for program, names in pairs(names_to_generate) do
	local list = {}
	for name in pairs(names) do list[#list + 1] = name end
	table.sort(list)
	for _, name in ipairs(list) do outside.print(("%s has to write: %s"):format(program, name)) end
end

local refused_by_rule = {}
for _, refusal in ipairs(refusals) do
	local rule = rule_of[refusal.key]
	if rule then refused_by_rule[rule] = (refused_by_rule[rule] or 0) + 1 else failures = failures + 1 end
	if not rule or shows_left then
		outside.print(("%s:%d %s ?  # not %s: %s"):format(refusal.path, refusal.line, refusal.name, refusal.new_name, refusal.reason))
	end
	if new_names[refusal.key] then new_names[refusal.key] = nil end
end
if shows_left then
	for _, line in ipairs(left_lines) do outside.print(line) end
end

if shows_settled then
	for key, rule in pairs(rule_of) do
		if new_names[key] then outside.print(names_by_key[key].place .. " " .. new_names[key] .. "  # by rule: " .. rule) end
	end
end

-- renamed[path .. "\0" .. name]: the new name of a function in the list of those without declared types. Renaming changes neither which functions these are nor their order, so
-- they are looked for in the sources before and after it.
local function renamed_functions()
	local before_by_path, after_by_path, renamed = {}, {}, {}
	for _, change in ipairs(changed) do before_by_path[change.path], after_by_path[change.path] = change.before, change.after end
	local function undeclared_in(source_by_path)
		local check = new_checker(repository, outside.names, files, function(path)
			local source = source_by_path[path] or outside.read(path)
			return source, outside.sha256(source)
		end)
		for path in pairs(source_by_path) do check(path) end
		local by_path = {}
		for _, declaration in ipairs(check.convention_declarations()["function"]) do
			by_path[declaration.file] = by_path[declaration.file] or {}
			table.insert(by_path[declaration.file], declaration.name)
		end
		return by_path
	end
	local old_names, renamed_names = undeclared_in(before_by_path), undeclared_in(after_by_path)
	for path in pairs(before_by_path) do
		local old, new = old_names[path] or {}, renamed_names[path] or {}
		if #old ~= #new then report(path .. ": other functions lack declared types after the renaming, so the list of them wasn't updated for this file")
		else for index, name in ipairs(old) do renamed[path .. "\0" .. name] = new[index] end end
	end
	return renamed
end

-- The lists in data/conventions identify fields and types by file and type name, and functions by file and name.
local function rename_exceptions()
	local renamed_members, renamed_types = {}, {}
	local all, checked = declared.start(), {}
	for key, symbol in pairs(names_by_key) do
		if new_names[key] and exported_names[symbol.name] then checked[symbol.path] = true end
	end
	for path in pairs(checked) do
		local chunk = syntax.parse(outside.read(path))
		all.add(path, chunk, (new_names_checker(repository, outside.names, files)(path, chunk)), true)
	end
	local found = all.finish()
	for _, declaration in ipairs(found.type) do
		local new_name = new_names[declaration.file .. ":" .. declaration.from]
		if new_name then renamed_types[declaration.file .. "\0" .. declaration.name] = new_name end
	end
	for _, declaration in ipairs(found.member) do
		local new_name = new_names[declaration.file .. ":" .. declaration.from]
		if new_name then renamed_members[declaration.file .. "\0" .. declaration.type .. "\0" .. declaration.name] = new_name end
	end
	local edits = {}
	local names_of_functions = renamed_functions()
	for _, convention in ipairs(repository.conventions) do
		local before = outside.read(convention.except)
		local after = before:gsub("[^\n]+", function(line)
			local place, names = line:match("^([^#:][^:]*):%s*(.*)$")
			if not place then return nil end
			local path, type_name = place:match("^(%S+) (%S+)$")
			local list = {}
			for name in names:gmatch("%S+") do
				local new_name = convention.each == "function" and names_of_functions[place .. "\0" .. name] or type_name and renamed_members[path .. "\0" .. type_name .. "\0" .. name] or (convention.each == "type" or convention.each == "undeclared_interface") and renamed_types[place .. "\0" .. name]
				list[#list + 1] = new_name or name
			end
			local new_type = type_name and renamed_types[path .. "\0" .. type_name]
			return (new_type and path .. " " .. new_type or place) .. ": " .. table.concat(list, " ")
		end)
		if after ~= before then edits[#edits + 1] = { path = convention.except, before = before, after = after, count = 0 } end
	end
	return edits
end

if uses_rules then
	local symbol_count = 0
	for key, rule in pairs(rule_of) do
		if new_names[key] then
			counts[rule], symbol_count, settled_uses = (counts[rule] or 0) + 1, symbol_count + 1, settled_uses + names_by_key[key].use_count
		end
	end
	for _, rule in ipairs(naming_rules.rules) do
		outside.print(("%6d renamed, %5d refused: %s"):format(counts[rule.rule_id] or 0, refused_by_rule[rule.rule_id] or 0, rule.rule_id))
	end
	local names = {}
	for name in pairs(left_count) do names[#names + 1] = name end
	table.sort(names, function(a, b) return left_count[a] == left_count[b] and a < b or left_count[a] > left_count[b] end)
	for index, name in ipairs(names) do names[index] = name .. " " .. left_count[name] end
	outside.print(("%d vague names: the rules settle %d (%d uses) and find %d correct, %d are left to be read. Left without a rule: %s"):format(vague_total, symbol_count, settled_uses, correct_count, vague_total - symbol_count - correct_count, table.concat(names, ", ")))
end

local total = 0
if is_writing and failures == 0 then
	for _, exception_list in ipairs(rename_exceptions()) do changed[#changed + 1] = exception_list end
	local disk = outside.programs().files
	write_changes_over_unchanged_files(source_edits, disk, outside.sha256, changed, report)
end
for _, change in ipairs(changed) do total = total + change.count end
outside.print(("rename: %d names in %d places of %d files%s"):format((function()
	local count = 0
	for key in pairs(new_names) do count = names_by_key[key].is_derived and count or count + 1 end
	return count
end)(), total, #changed, is_writing and failures == 0 and "" or ", nothing written"))
return failures == 0
