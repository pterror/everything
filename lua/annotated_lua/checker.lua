-- Checks files, each once: parses them, finds their names, and walks them. What a file requires is checked before it is walked.
-- Only files that require each other in a circle, and those above them, are walked inside of each other.
--
-- check.find_kept(paths) -> left, first: finds the kept results of files and of all that they require without walking
--   any. left: those of `paths` that it has no result for. first: the files that have to be walked before more can be
--   known. It is nil without a cache. check.is_done(path): whether it has a result. check.resolve: of names.lua
-- checker(repository, inside, files, read, has_facts, cache, staying) -> check. The first three as names.lua wants them, and inside.library = { path, source }, that of
-- lua_library.lua; read(path) -> its
-- source, and with a cache the SHA-256 of that; has_facts?: whether check.facts is there. Then nothing of a file is dropped, and
-- otherwise all but what interface.lua keeps. cache?: a store of cache.lua, for what earlier runs found, see kept.lua. A file with
-- an error is never in it
-- staying?: for a program that stays and checks again and again, each time with a new checker and the same cache (helper.lua):
--   wants_facts(path, at) -> whether take_facts(path, facts, at) is to be called once this file was walked, which it then is even
--     if its result is kept. at: a text that stands for the file and all that its types depend on, or nil if nothing is kept of it
--   find_failed(path) -> what keep_failed(path, failed) was told of a file with errors, if nothing that it depends on has changed
--   pause(): called again and again while a file is walked
--   check.forget(path): makes it as if this file hadn't been checked, so that it can be checked again with another source. Only for the one that was walked
--     last, if none of the others requires it, directly or not
--   check.file_of(object): of interface.lua, for the types in facts
-- check.types: of types.lua, for the types in facts, with string_library: what a String has as fields
-- check.file(path) -> { type_names(), type_named(name) } of a file that was checked: what it declares, for those that require it
-- check(path); check.errors() -> all errors so far, in the form of lua/annotated_lua/source_file.lua, sorted
-- check.convention_declarations() -> { ["function"], undeclared_interface, loaded_implementation }: what the conventions of the repository decide about (conventions.lua), in all checked files, sorted. They aren't in errors()
--   function: what undeclared_functions.lua finds in files with types. undeclared_interface: the types of object_creations.lua that aren't declared as interfaces, each once. Neither is
--     of files that a program of ours makes, and the types aren't of files in named_by_others either
--   loaded_implementation: each `require` of a file that creates an object of an interface that another file declares. name: the loaded file
-- check.facts(path): see facts.lua. check.checked() -> the paths of all files that were checked, each after those it requires
local new_assigned = require("annotated_lua.assigned")
local new_names = require("annotated_lua.names")
local new_types = require("annotated_lua.types")
local new_definitions = require("annotated_lua.definitions")
local new_errors = require("annotated_lua.errors")
local read_facts = require("annotated_lua.facts")
local new_closing = require("annotated_lua.closing")
local new_interface = require("annotated_lua.interface")
local new_kept = require("annotated_lua.kept")
local messages = require("annotated_lua.messages")
local new_annotations = require("annotated_lua.annotations")
local new_walker = require("annotated_lua.walk")
local new_undeclared_functions = require("annotated_lua.undeclared_functions")
local new_object_creations = require("annotated_lua.object_creations")
local library_facts = require("annotated_lua.library")
local typed = require("annotated_lua.typed")
local third_party_and_generated_files = require("annotated_lua.third_party_and_generated_files")
local read_declared = require("annotated_lua.declared_library")
local in_order = require("annotated_lua.in_order")
local readonly = require("annotated_lua.readonly")
local scan = require("annotated_lua.scan")
local find_changes = require("annotated_lua.filled")
local syntax = require("annotated_lua.syntax")
local find_uses = require("annotated_lua.uses")
local signatures_below = require("annotated_lua.signatures_below")

-- The library as types: globals = { [name] = type }, with a table for each library. Its declared types go into types.provided.
-- declared: of declared_library.lua
local function read_library(state, types, annotations, declared)
	local letters, own = nil, { Iteration = state.iteration, Written = state.written }
	local function named(node, is_constructor)
		local name = node.name
		local is_letter = name:find("^%u%d?$")
		if is_constructor then
			return not is_letter and not own[name] and name ~= "Ordered"
		elseif own[name] then
			return own[name]
		elseif name == "Ordered" then
			-- A type like others, but one that has an order.
			local type = types.var(1)
			types.constrain(type, { kind = "ordered", level = 1 }, {})
			return type
		end
		assert(is_letter, "in lua_library.lua: there is no type " .. name)
		letters[name] = letters[name] or types.var(1)
		return letters[name]
	end
	local resolve = annotations(named, function(node, message)
		error("in lua_library.lua: " .. message)
	end)

	-- Each way to return but one gives only nil: then all results are there, or none is.
	local function are_together(results)
		local lines = results.lines
		local is_nothing = lines ~= nil and #lines == 2
		for _, type in ipairs(is_nothing and lines[2] or {}) do
			is_nothing = is_nothing and type == types.NIL
		end
		return is_nothing or nil
	end
	-- What is known of the functions of a path besides their types. first: the declaration of the one that comes first
	local function facts_of(path, first)
		local facts = {}
		for key, value in pairs(library_facts.facts[path] or {}) do
			facts[key] = value
		end
		for index, param in ipairs(first.params or {}) do
			-- These take nil or any type, so that nothing is there wouldn't be noticed by the type.
			if not param.is_rest and param.type.type == "Name" and (param.type.name == "Top" or param.type.name:find("^%u%d?$")) then
				facts.counts = index
			end
		end
		return next(facts) and facts or nil
	end
	local function read(declaration, facts)
		letters = {}
		local type = resolve(declaration.type)
		if type.kind == "function" then
			type.facts, type.is_library = facts, true
			type.results.sure, type.results.are_together = facts and facts.gives or #type.results, are_together(type.results)
			local iterator = type.results[1]
			if iterator and iterator.kind == "function" then
				-- One that is made of a function of ours can run that, as what create_step_function returns does.
				iterator.is_library, iterator.results.are_together = true, true
				for _, param in ipairs(type.params) do
					iterator.is_library = iterator.is_library and not types.takes_function(param)
				end
			end
		end
		return types.generalize({ type }, 0)[1]
	end

	local paths, forms_of = {}, {}
	for _, declaration in ipairs(declared) do
		local path = declaration.path
		if declaration.is_type then
			local type = resolve(declaration.type)
			assert(type.kind == "prim" and declaration.parent, "in lua_library.lua: " .. path .. " isn't a plain type that extends another")
			types.provided[path] = { kind = "prim", name = path, plain = type.plain, declared = true, file = "" }
			types.extend(types.provided[path], resolve(declaration.parent), "")
		elseif not forms_of[path] then
			forms_of[path], paths[#paths + 1] = {}, path
		end
		if not declaration.is_type then
			table.insert(forms_of[path], declaration)
		end
	end
	-- What the members of an interface are in code, where they are only declared: see declared_interfaces.lua. Nothing else is one, and nothing can be done with it.
	types.provided.InterfaceMember = { kind = "prim", name = "InterfaceMember", declared = true, file = "" }
	local globals = {}
	for _, path in ipairs(paths) do
		local facts, forms = facts_of(path, forms_of[path][1]), {}
		for index, declaration in ipairs(forms_of[path]) do
			local one = read(declaration, facts)
			forms[index] = { type = one, count = #((one.body or one).params or {}) }
		end
		local found = forms[1].type
		if #forms > 1 then
			-- As a value, it is the first one.
			local first = types.instantiate(found)
			found = { kind = "function", params = first.params, results = first.results, forms = forms, is_library = true, facts = facts }
		end
		local library, name = path:match("^(%w+)%.(%w+)$")
		if library then
			globals[library] = globals[library] or { kind = "table", declared = true, name = library, library = library, fields = {}, order = {} }
			globals[library].fields[name] = { get = found }
		else
			globals[path] = found
		end
	end
	return globals
end

return function(repository, inside, files, read, has_facts, cache, staying)
	local state = { level = 0, assigned = new_assigned(), pause = staying and staying.pause }
	local types = new_types(state)
	state.use = new_definitions(state, types).use
	local close, find_undeclared_functions, find_object_creations = new_closing(types), new_undeclared_functions(types), new_object_creations(types)
	state.iteration = { kind = "prim", name = "Iteration" }
	state.written = { kind = "prim", name = "literal that is written there" }
	local annotations = new_annotations(types)
	local library = { globals = read_library(state, types, annotations, read_declared(inside.library.source)), instead = library_facts.instead }
	state.string_library = { kind = "table", declared = true, name = "String", library = "string", fields = library.globals.string.fields,
		order = {} }
	types.string_library = state.string_library

	local interface = new_interface(state, types, library.globals, cache)

	-- state.reports: how many errors there were, also those that aren't shown
	state.reports = 0
	-- by_origin: weak, as what nobody can reach any more isn't the origin of another error
	local problems, by_place, by_origin = {}, {}, {}
	-- One mistake gives one error: one for each place, and one for each place that a nil comes from, which names the others
	-- in the same file.
	function state.report(problem)
		if state.names then
			return
		end
		local place = problem.file .. " " .. problem.from
		by_origin[problem.file] = by_origin[problem.file] or setmetatable({}, { __mode = "k" })
		local origin, by_origin = problem.origin, by_origin[problem.file]
		problem.origin = nil
		state.reports = state.reports + 1
		if by_place[place] then
			return
		end
		by_place[place] = problem
		if origin and by_origin[origin] then
			local first = by_origin[origin]
			first.repeated_at = first.repeated_at or {}
			first.repeated_at[#first.repeated_at + 1] = { file = problem.file, from = problem.from, to = problem.to }
			return
		elseif origin then
			by_origin[origin] = problem
		end
		problems[#problems + 1] = problem
	end
	local describe_error = new_errors.errors(read, types)
	state.failed = 0
	-- What a file without types may do is up to it, but not which names it uses: a field that a declared type of a file with types doesn't have is an error there, and nothing else.
	-- has_names_only(path): whether that is how this file is checked. Those that aren't checked at all are walked like the others, and check.lua leaves out what is found.
	local checks_names, has_types = {}, {}
	local function has_names_only(path)
		if checks_names[path] == nil then
			local is_typed, reason, _, unchecked_because = true, nil, nil, nil
			if repository.typed_places then is_typed, reason, _, unchecked_because = typed(repository, path) end
			checks_names[path], has_types[path] = not is_typed and reason ~= nil and not unchecked_because, is_typed
		end
		return checks_names[path]
	end
	-- state.names: of such a file while it is walked, otherwise nil. A value can be one of several types, and the file needn't test which. So a missing field only counts if no type has it
	-- that gets to that place. add_known(site, key): one has it. add_missing(site, key, problem): one hasn't
	local function new_name_check()
		local known, missing = {}, {}
		local function keys_at(site)
			known[site.node] = known[site.node] or {}
			return known[site.node]
		end
		return { add_known = function(site, key)
			if site and site.node then keys_at(site)[key] = true end
		end, add_missing = function(site, key, problem)
			missing[#missing + 1] = { keys = keys_at(site), key = key, problem = problem }
		end, finish = function(report)
			for _, one in ipairs(missing) do
				if not one.keys[one.key] then report(one.problem) end
			end
		end }
	end
	local function is_named_elsewhere(table)
		local file = table.kind == "table" and (table.file or table.found_in)
		return file and file ~= state.path and (table.declared or table.closed) and not has_names_only(file) and has_types[file] or false
	end
	function state.fail(kind, lhs, rhs, from, to, key)
		state.failed = state.failed + 1
		if not state.names then
			return state.report(describe_error(state.site, state.inside, state.is_inner, kind, lhs, rhs, from, to, key))
		end
		if kind == "no field" and is_named_elsewhere(lhs) or kind == "extra" and is_named_elsewhere(rhs) then
			state.names.add_missing(to, key, describe_error(state.site, state.inside, state.is_inner, kind, lhs, rhs, from, to, key))
		end
	end
	state.fail_later = state.fail

	local find_names, resolve = new_names(repository, inside, files)
	local walk = new_walker(state, types, annotations, library)
	-- checking: the files being checked now, each because the one before it requires it.
	-- results[path]: { is_checked, known_files, packed?, types_at?, type?, file?, facts?, taken? }. packed: until another
	--   file requires it. types_at: where that is in the cache, if it was found there. kept.lua adds an identity and units
	--   keeps_all: it takes part in a circle, or requires a file that does. Then types of files that aren't done are in it
	--   taken: { [call of require] = { fields?, names } }: what a file that was walked took of each file that it requires.
	--     fields: the keys that it reads of what that file returns, or nil if it can do anything with it.
	--     names: { [name] = true }: the types that it asked for by name, or false once it asked for all names
	local results, checking, checked = {}, {}, {}
	local walk_file, parse
	local kept = cache and new_kept(cache, resolve, results, function(path)
		walk_file(path, parse(path, (read(path))))
	end)
	state.known_files, state.compared, state.passed, state.lent, state.extended, state.created_types = {}, {}, {}, {}, {}, {}
	local function know(files)
		for path in pairs(files or {}) do
			state.known_files[path] = true
		end
	end

	-- errors: those of names.lua
	local function report_names(file, errors, annotations_in)
		local function is_within(nodes, place)
			for _, node in ipairs(nodes) do
				if node.from <= place.from and place.to <= node.to then
					return true
				end
			end
			return false
		end
		for _, one in ipairs(errors) do
			local is_undeclared, name = one.message:find("is not declared", 1, true), file.source:sub(one.from, one.to)
			one.file = file.path
			if is_undeclared then
				-- One missing or misspelled declaration is one mistake, wherever the name is used.
				one.origin = file.path .. " " .. name
				local meant = is_within(annotations_in, one) and new_errors.similar(name, file.type_names(true))
				one.help = meant and messages.did_you_mean(meant) or nil
			end
			if not is_undeclared or not is_within(file.refused, one) then
				state.report(one)
			end
		end
	end

	-- The result of a checked file, with its types.
	local function with_types(path)
		local result = results[path]
		if state.pause then
			state.pause()
		end
		if result.types_at then
			result.packed, result.types_at = kept.types(result), nil
			if not result.packed then
				-- It was there when the result was found.
				walk_file(path, parse(path, (read(path))))
				result = results[path]
			end
		end
		if result.packed then
			for _, other in ipairs(result.packed.files) do
				if other ~= "" then
					with_types(other)
				end
			end
			local by_name, listed = {}, {}
			local type, names = interface.unpack(result.packed, path)
			for _, one in ipairs(names) do
				by_name[one.name] = by_name[one.name] or one.type
				listed[#listed + 1] = one.is_listed and one.name or nil
			end
			result.type, result.packed = type, nil
			result.file = { path = path, type_named = function(name) return by_name[name] end,
				type_names = function() return listed end }
		end
		return result
	end

	-- What the file at the top of `checking` gets from one that it requires. node: the call of `require`. fields?: the
	-- keys that it reads of what it gets, if it does nothing else with it: see uses.lua
	local function hand_out(path, node, fields)
		local result = with_types(path)
		for other in in_order(result.known_files or {}) do
			-- What it says of the types of others.
			with_types(other)
		end
		know(result.known_files)
		local taker = results[checking[#checking]]
		if result.keeps_all then
			taker.keeps_all = true
		end
		local inner = result.file
		local taken = taker.taken[node] or { fields = fields, names = {} }
		taker.taken[node] = taken
		if not fields then
			taken.fields = nil
		end
		-- All that a file learns of the types that another one names, it learns here.
		local file = inner and setmetatable({
			type_named = function(name)
				if taken.names then
					taken.names[name] = true
				end
				return inner.type_named(name)
			end,
			-- A file that can't be parsed has none.
			type_names = inner.type_names and function(...)
				taken.names = false
				return inner.type_names(...)
			end,
		}, { __index = inner })
		-- What isn't known of a file that can't be read is found out by each one for itself.
		return result.type or types.var(0), file
	end
	local function pack(result, path, type)
		local names, file = {}, result.file
		for index, name in ipairs(file.type_names()) do
			names[index] = { name = name, type = file.type_named(name), is_listed = true }
		end
		for _, name in ipairs(file.other_names()) do
			names[#names + 1] = { name = name, type = file.type_named(name), is_listed = false }
		end
		result.packed, result.file = interface.pack(path, type, names), nil
	end
	-- What `made_for` of functions of other files is in the file being checked: set, or taken back for a while
	local function lend(is_lent)
		for func, type in pairs(state.lent) do
			func.made_for = is_lent and type or nil
		end
	end

	-- -> { file, chunk?, problem?, names?, errors?, requires, modules }. requires: the paths, in the order of the source;
	-- modules: the same as they are written there
	function parse(path, source, wants_facts)
		local file = { path = path, source = source, type_named = function() end }
		file.kept = (has_facts or wants_facts) and read_facts.new() or nil
		local chunk, problem = syntax.parse(file.source)
		if not chunk then
			problem.file = path
			return { file = file, problem = problem, requires = {}, modules = {} }
		end
		local names, errors = find_names(path, chunk)
		local requires, modules = {}, {}
		for index, one in ipairs(names.requires) do
			requires[index], modules[index] = one.file, one.name
		end
		return { file = file, chunk = chunk, names = names, errors = errors, requires = requires, modules = modules }
	end

	-- has_circle[path]: whether it requires a file, directly or not, that requires itself. settling: those `settle` is at now
	local has_circle, settling = {}, {}
	-- only_kept: no file is walked. A file whose result isn't kept, or that requires such a file, is in `unkept` then,
	-- and nothing else is known of it afterwards. first_unkept: those of them whose required files are all done
	-- asked[path] = { source, key, requires, uses }: what was read of a file while only_kept, for when it is asked again
	local only_kept, unkept, first_unkept, asked = false, {}, {}, {}
	-- Checks a file and all that it requires, unless there is a circle in that. Returns whether it is done.
	local function settle(path)
		if results[path] then
			return results[path].is_checked and not results[path].keeps_all
		elseif settling[path] or has_circle[path] or only_kept and unkept[path] then
			return false
		end
		settling[path] = true
		local source, hash, key, requires, uses, own
		local was_asked = asked[path]
		if was_asked then
			source, key, requires, uses = was_asked[1], was_asked[2], was_asked[3], was_asked[4]
		else
			source, hash = read(path)
		end
		if kept and not was_asked then
			key, requires, uses = kept.requires(path, has_names_only(path) and "names " .. hash or hash)
		end
		-- What isn't kept yet can be by the time it is asked again: another process may have walked the file.
		if only_kept and requires then
			asked[path] = { source, key, requires, uses }
		end
		if not requires and only_kept then
			settling[path], unkept[path], first_unkept[#first_unkept + 1] = nil, true, path
			return false
		elseif not requires then
			own = parse(path, source)
			requires = own.requires
		end
		for _, other in ipairs(requires) do
			if not settle(other) then
				settling[path] = nil
				if only_kept then
					unkept[path] = true
				else
					has_circle[path] = true
				end
				return false
			end
		end
		settling[path] = nil
		if not kept then
			walk_file(path, own)
			return true
		end
		local found = uses and kept.find(key, requires, uses)
		local failed = not found and staying and staying.find_failed(path)
		local wants_facts = staying and staying.wants_facts(path, found and found.at)
		if found and not wants_facts then
			results[path], checked[#checked + 1], asked[path] = found, path, nil
			return true
		elseif failed and not wants_facts then
			local again = failed.result
			results[path], checked[#checked + 1], asked[path] = { is_checked = true, known_files = again.known_files, packed = again.packed, requires = again.requires, convention_findings = again.convention_findings,
				identity = again.identity, units = again.units }, path, nil
			for _, problem in ipairs(failed.problems) do
				state.report(problem)
			end
			return true
		elseif only_kept then
			unkept[path], first_unkept[#first_unkept + 1] = true, path
			return false
		end
		asked[path] = nil
		walk_file(path, not wants_facts and own or parse(path, source, wants_facts), key)
		return true
	end
	-- Finds the kept results of files and of all that they require, and walks none: -> those of `paths` that it has no
	-- result for, and the files that have to be walked before more can be known.
	local function find_kept(paths)
		local left = {}
		only_kept, unkept, first_unkept = true, {}, {}
		for _, path in ipairs(paths) do
			if not settle(path) and not results[path] then
				left[#left + 1] = path
			end
		end
		only_kept = false
		return left, first_unkept
	end

	-- What a file that was walked took of each file that it requires, in the form that kept.lua keeps.
	local function uses_of(result, own)
		local uses = {}
		for index, one in ipairs(own.names.requires) do
			local taken = result.taken[one.call]
			-- What the walk didn't come to isn't known.
			uses[index] = false
			if taken and taken.fields and taken.names then
				local names = {}
				for name in pairs(taken.names) do
					names[#names + 1] = name
				end
				table.sort(names)
				uses[index] = { fields = taken.fields, names = names }
			end
		end
		return uses
	end

	-- node?: the call of `require`, in the file being checked. fields?: as `hand_out` has it
	local function check(path, node, fields)
		local result = results[path]
		if result and result.is_checked then
			return hand_out(path, node, fields)
		elseif result then
			local files = { path }
			for index = #checking, 1, -1 do
				results[checking[index]].keeps_all = true
				table.insert(files, 1, checking[index])
				if checking[index] == path then
					break
				end
			end
			state.report({ file = checking[#checking], from = node.from, to = node.to, message = messages.require_cycle(files) })
			know(result.known_files)
			return types.var(0), result.file
		end
		if not settle(path) then
			walk_file(path, parse(path, (read(path)), staying and staying.wants_facts(path)))
		end
		if node then
			return hand_out(path, node, fields)
		end
	end

	-- own: from `parse`. key?: of kept.lua, for a file that is kept if the walk finds no error
	function walk_file(path, own, key)
		local result, chunk, names = { file = own.file, taken = {} }, own.chunk, own.names
		local reports, first_problem, first_place = state.reports, #problems + 1, readonly.last_place()
		results[path] = result
		if not chunk then
			state.report(own.problem)
			result.is_checked = true
			return
		end
		local level, site, before, open_counts, outer_names = state.level, state.site, state.known_files, state.open_counts, state.names
		local outer, compared, passed, lent, extended, created_types = state.path, state.compared, state.passed, state.lent, state.extended, state.created_types
		lend(false)
		state.open_counts, state.path = {}, path
		state.compared, state.passed, state.lent, state.extended, state.created_types = {}, {}, {}, {}, {}
		state.known_files = { [path] = true }
		result.known_files = state.known_files
		state.level = 0
		state.names = has_names_only(path) and new_name_check() or nil
		checking[#checking + 1] = path
		local found = scan(chunk, names.declarations)
		found.fields_read = find_uses(chunk, names)
		local facts = result.file.kept and read_facts.read(result.file, chunk, names, found)
		result.facts = has_facts and facts or nil
		local type, named_types = walk(result.file, chunk, names, found, check)
		find_changes(chunk, names, found, function(node, put, name, is_earlier)
			-- What is in the brackets of an item without a name, as in list[#list + 1], is another one by then.
			local target = put.type == "Index" and own.file.source:sub(put.from, put.to)
			local can_reach = target and (put.named or put.key.type == "String")
			target = target and #target <= 50 and not target:find("\n") and target
			local message, help = messages.changed_after(name.name, target and "'" .. target .. "'" or "a table", is_earlier, can_reach and target or nil)
			state.report({ file = path, from = node.from, to = node.to, message = message, help = help,
				places = { { file = path, from = put.from, to = put.to, text = messages.label.put } } })
		end)
		types.check_counts()
		local is_generated = third_party_and_generated_files.is_generated_source(repository, own.file.source)
		-- Annotations only name types, and load nothing when the program runs.
		-- Of each `require` that loads something, which one of result.requires it is, and the bytes of the call
		local loads = {}
		for index, one in ipairs(names.requires) do
			if one.level == 0 then loads[#loads + 1], loads[#loads + 2], loads[#loads + 3] = index, one.call.from, one.call.to end
		end
		result.requires = own.requires
		result.convention_findings = {
			is_generated = is_generated, loads = loads,
			undeclared_functions = not state.names and has_types[path] and not is_generated and find_undeclared_functions(type, path, found.functions) or {},
			object_creations = not state.names and has_types[path] and find_object_creations(state.created_types, state.extended, path, state.known_files) or {},
		}
		close(type, named_types, path, chunk)
		readonly.freeze(first_place)
		report_names(result.file, own.errors, found.annotations)
		for _, one in ipairs(signatures_below(result.file.source, chunk)) do
			one.file = path
			state.report(one)
		end
		if state.names then
			local finish = state.names.finish
			state.names = nil
			finish(state.report)
		end
		result.is_checked = true
		if #state.extended == 0 then
			-- Nobody has to know that a file is there if it only says something of its own types.
			result.known_files[path] = nil
		end
		if has_facts or result.keeps_all then
			result.type = type
		else
			pack(result, path, type)
		end
		checking[#checking] = nil
		lend(false)
		state.level, state.site, state.known_files, state.open_counts, state.path = level, site, before, open_counts, outer
		state.names = outer_names
		state.compared, state.passed, state.lent, state.extended, state.created_types = compared, passed, lent, extended, created_types
		lend(true)
		checked[#checked + 1] = path
		if kept and result.packed then
			kept.add(path, result, key and state.reports == reports
				and { key = key, modules = own.modules, requires = own.requires, uses = uses_of(result, own) } or nil)
		end
		result.taken = nil
		if staying and result.packed and state.reports > reports then
			local own = {}
			for index = first_problem, #problems do
				own[#own + 1] = problems[index]
			end
			staying.keep_failed(path, { problems = own, result = { known_files = result.known_files, packed = result.packed, requires = result.requires, convention_findings = result.convention_findings,
				identity = result.identity, units = result.units } })
		end
		if staying and facts then
			staying.take_facts(path, facts, result.at)
		end
	end

	-- See the head.
	local function forget(path)
		local left = {}
		for _, problem in ipairs(problems) do
			if problem.file ~= path then
				left[#left + 1] = problem
			end
		end
		-- Those that aren't in `problems`, as another one names them, are here too.
		for place, problem in pairs(by_place) do
			if problem.file == path then
				by_place[place] = nil
			end
		end
		problems, results[path], by_origin[path], has_circle[path] = left, nil, nil, nil
		if kept then
			kept.forget(path)
		end
		if checked[#checked] == path then
			checked[#checked] = nil
		end
	end

	return setmetatable({ resolve = resolve, find_kept = kept and find_kept, is_done = function(path)
		return results[path] ~= nil
	end, forget = forget, file_of = interface.file_of, types = types, file = function(path)
		return results[path] and results[path].is_checked and with_types(path).file
	end, facts = function(path)
		return results[path] and results[path].facts
	end, checked = function()
		return checked
	end, convention_declarations = function()
		local functions, interfaces, loads = {}, {}, {}
		-- interfaces_of[path]: the names of the interfaces that a file implements. first_creation: of each undeclared one, the one in the first file
		local interfaces_of, first_creation = {}, {}
		-- `checked` has a file twice if it had to be walked again.
		for _, result in pairs(results) do
			local findings = result.convention_findings
			for _, one in ipairs(findings and findings.undeclared_functions or {}) do functions[#functions + 1] = one end
			for _, creation in ipairs(findings and findings.object_creations or {}) do
				if creation.is_interface then
					interfaces_of[creation.creating_file] = interfaces_of[creation.creating_file] or {}
					interfaces_of[creation.creating_file][creation.type_name] = true
				else
					local declaring = results[creation.declaring_file]
					local is_ours = not (declaring and declaring.convention_findings and declaring.convention_findings.is_generated) and not (repository.named_by_others or {})[creation.declaring_file]
					local key = creation.declaring_file .. "\0" .. creation.type_name
					if is_ours and not (first_creation[key] and first_creation[key].creating_file <= creation.creating_file) then first_creation[key] = creation end
				end
			end
		end
		for _, creation in pairs(first_creation) do
			interfaces[#interfaces + 1] = { kind = "undeclared_interface", file = creation.declaring_file, name = creation.type_name, from = creation.from, to = creation.to,
				message = messages.undeclared_interface(creation.type_name, creation.creating_file) }
		end
		for path, result in pairs(results) do
			local own_loads = result.convention_findings and result.convention_findings.loads or {}
			for at = 1, #own_loads, 3 do
				local loaded_file = result.requires[own_loads[at]]
				if interfaces_of[loaded_file] then
					local interface_names = {}
					for name in in_order(interfaces_of[loaded_file]) do interface_names[#interface_names + 1] = name end
					loads[#loads + 1] = { kind = "loaded_implementation", file = path, name = loaded_file, from = own_loads[at + 1], to = own_loads[at + 2], message = messages.loaded_implementation(loaded_file, interface_names) }
				end
			end
		end
		for _, list in ipairs({ functions, interfaces, loads }) do
			table.sort(list, function(a, b)
				if a.file ~= b.file then return a.file < b.file end
				return a.from < b.from
			end)
		end
		return { ["function"] = functions, undeclared_interface = interfaces, loaded_implementation = loads }
	end, errors = function()
		table.sort(problems, function(a, b)
			if a.file ~= b.file then
				return a.file < b.file
			elseif a.from ~= b.from then
				return a.from < b.from
			end
			return a.message < b.message
		end)
		return problems
	end }, { __call = function(_, path)
		if not results[path] then
			check(path)
		end
	end })
end
