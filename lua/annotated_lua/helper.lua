-- The checker as a LanguageAssistant of lua/writing/language_assistant.lua: errors, types, where a name comes from and where it is used, for the Lua files of a folder with the
-- texts that are open. What it says of a text is what a new check of the same texts says.
--
-- helper(outside, { tools, read, list }) -> helper, texts. outside: of starting.lua. tools: { now_ms, schedule } of lua/results.lua. read, list: as in texts.lua
--   texts: of texts.lua. texts.was_changed has to be called when others change files of the folder: the answers are about what they were until then
--
-- What it does after a change: every answer is from a checker over the store that check.lua also uses (kept.lua), so a file is only walked if it can have
--   another result. If only the text that was asked about last has changed, the checker is used again, with the types of others that it has already.
--   Everything runs in pieces, and in this order: what is asked about a text; the problems of texts other than the one that is written in; uses in the whole
--   folder. A change begins what isn't done yet anew.
-- What it keeps: texts, hashes and what follows from them for each file, but never of two states of one; the facts of MOST_VIEWS texts; the store for as
--   many bytes as recent.lua says. A checker is replaced after so many files.
-- A text that can't be parsed has that problem alone. The rest is told from its last version that could be, as far as still_true.lua and naming.lua say that it holds
local checker = require("annotated_lua.checker")
local describe = require("annotated_lua.describing")
local new_naming = require("annotated_lua.naming")
local read_declared = require("annotated_lua.declared_library")
local new_recent = require("annotated_lua.recent")
local new_texts = require("annotated_lua.texts")
local repository = require("pdog.conventions")
local signatures_below = require("annotated_lua.signatures_below")
local still_true = require("annotated_lua.still_true")
local syntax = require("annotated_lua.syntax")
local typed = require("annotated_lua.typed")
local source_file = require("annotated_lua.source_file")
local third_party_and_generated_files = require("annotated_lua.third_party_and_generated_files")

-- In seconds: how long something runs until others have their turn.
local SLICE = 0.01
local MOST_VIEWS, MOST_CHECKS, MOST_PARTS = 3, 30, 300
local MOST_BYTES = 48 * 1024 * 1024
-- The levels at which something runs, the first first.
local ASKED, PROBLEMS, USES = 1, 2, 3

local function is_typed(path)
	return (typed(repository, path))
end

return function(outside, options)
	local results = outside.library("results")
	local helpers = outside.library("writing.language_assistant")
	local tools, clock, sha256 = options.tools, outside.clock, outside.sha256
	local texts = new_texts({ read = options.read, list = options.list, sha256 = sha256, repository = repository, inside = outside.names })
	local disk = assert(outside.cache(), "there is no folder for what the checker keeps: HOME or XDG_CACHE_HOME has to say where")
	local has_written, put = false, disk.put
	disk.put = function(...)
		has_written = true
		return put(...)
	end
	local cache = new_recent(disk, MOST_BYTES, texts.is_saved)

	-- library: as naming.lua takes it. texts[first byte of the name] = the declaration as it is written
	local library = { path = outside.names.library.path, places = {}, texts = {} }
	for _, one in ipairs(read_declared(outside.names.library.source)) do
		local name = one.name.type == "Index" and one.name.key or one.name
		library.places[one.path] = library.places[one.path] or {}
		table.insert(library.places[one.path], { from = name.from, to = name.to })
		library.texts[name.from] = one.text
	end

	-- What runs -------------------------------------------------------------------------------------------------------
	local queues, is_awake, slice_start, pause_now = { {}, {}, {} }, false, 0, nil
	local function pause()
		if pause_now and clock() - slice_start > SLICE then
			pause_now()
		end
	end
	-- failed[path] = { state, failed }: of checker.lua's keep_failed. sessions[level]: the checker that was used last there
	local failed, sessions = {}, {}
	local step
	local function wake()
		if not is_awake then
			is_awake = true
			tools.schedule(step, tools.now_ms())
		end
	end
	local function begin(job)
		job.moment = texts.moment()
		job.go_on = create_step_function(function(stand_still)
			job.pause = function()
				stand_still()
			end
			pause_now = job.pause
			job.result = job.body(job)
		end)
	end
	function step()
		is_awake = false
		local queue = #queues[1] > 0 and queues[1] or #queues[2] > 0 and queues[2] or queues[3]
		local job = queue[1]
		if not job then
			if has_written then
				has_written = false
				disk.finish()
			end
			return
		end
		if job.moment ~= texts.moment() then
			begin(job)
		end
		slice_start, pause_now = clock(), job.pause
		local is_done
		local worked, why = pcall(function()
			is_done = job.go_on()
		end)
		pause_now = nil
		if not worked and why:find("cannot read", 1, true) and not job.has_looked then
			-- Somebody removed the file, and nobody said so yet.
			job.has_looked = true
			texts.was_changed()
		elseif not worked or is_done then
			table.remove(queue, 1)
			for level = PROBLEMS, USES do
				if #queues[level] == 0 then
					-- What it knows is large, and little of it is needed again.
					sessions[level] = nil
				end
			end
			job.is_over = true
			job.told(not worked and results.failed(why) or job.result)
		end
		wake()
	end
	-- body() -> a Result. It is called again if the texts change before it is done.
	local function run(level, told, body)
		local job = { body = body, told = told }
		table.insert(queues[level], job)
		wake()
		return { cancel = function()
			if job.is_over then
				return
			end
			job.is_over = true
			for index, one in ipairs(queues[level]) do
				if one == job then
					table.remove(queues[level], index)
					break
				end
			end
			tools.schedule(function()
				told({ discriminator = "stopped" })
			end, tools.now_ms())
		end }
	end

	-- What is known of files --------------------------------------------------------------------------------------------
	local function read(path)
		local text, hash = texts.read(path)
		if not text then
			error("cannot read " .. path, 0)
		end
		return text, hash
	end
	local function find_failed(path)
		local one = failed[path]
		return one and one.state == texts.reach(path).state and one.failed or nil
	end

	-- session = { check, paths, hashes, below, last, count, is_busy }: hashes[path]: of what was read. below[path]: whether another file that was checked
	-- requires it, directly or not. last: what was checked last
	-- own?: { text, hash }: what counts as the text of the path instead of what is there
	local function new_session(path, own)
		local session = { paths = texts.paths(), hashes = {}, below = {}, count = 0, own = own }
		session.check = checker(repository, outside.names, session.paths, function(one)
			if own and one == path then
				return own[1], own[2]
			end
			local text, hash = read(one)
			session.hashes[one] = hash
			return text, hash
		end, false, cache, {
			wants_facts = function(one, at)
				return one == session.target and session.wants_facts(at)
			end,
			take_facts = function(one, facts, at)
				if one == session.target then
					session.facts, session.at = facts, at
				end
			end,
			find_failed = function(one)
				return not (own and one == path) and find_failed(one) or nil
			end,
			keep_failed = function(one, what)
				if not (own and one == path) then
					failed[one] = { state = texts.reach(one).state, failed = what }
				end
			end,
			pause = pause,
		})
		return session
	end
	-- Whether a session can check this path now. One that did it already forgets it, which only goes for the last one.
	local function can_go_on(session, path)
		if not session or session.own or session.is_busy or session.count >= MOST_CHECKS or session.paths ~= texts.paths() or texts.reach(path).is_circle then
			return false
		end
		local forgotten = session.check.is_done(path) and path or nil
		for one, hash in pairs(session.hashes) do
			local _, now = texts.read(one)
			if now ~= hash then
				if forgotten and forgotten ~= one then
					return false
				end
				forgotten = one
			end
		end
		if forgotten then
			if forgotten ~= session.last or session.below[forgotten] then
				return false
			end
			session.check.forget(forgotten)
			session.hashes[forgotten] = nil
		end
		return true
	end
	-- wants_facts(at) -> whether it has to be walked for the facts; at: what checker.lua says. -> problems, facts, at, check
	local function check_file(level, path, own, wants_facts)
		local session = sessions[level]
		if own or not can_go_on(session, path) then
			session = new_session(path, own)
			sessions[level] = session
		end
		session.is_busy, session.target, session.wants_facts, session.facts, session.at = true, path, wants_facts, nil, nil
		session.check(path)
		session.is_busy, session.last, session.count = false, path, session.count + 1
		local reach = texts.reach(path)
		for one in pairs(reach.files) do
			session.below[one] = session.below[one] or one ~= path
		end
		if reach.is_circle then
			-- Results of a circle have parts of each other, so none of them can be forgotten.
			sessions[level] = nil
		end
		local problems = {}
		for _, one in ipairs(session.check.errors()) do
			problems[#problems + 1] = one.file == path and one or nil
		end
		return problems, session.facts, session.at, session.check
	end

	-- The parts of naming.lua of any file as it is now, or nil: { hash, parts or false }
	local new_parts, old_parts, parts_count = {}, {}, 0
	local function parts_of(path)
		local text, hash = texts.read(path)
		local known = new_parts[path] or old_parts[path]
		if not known or known[1] ~= hash then
			local chunk = text and syntax.parse(text)
			local parts = chunk and new_naming(path, chunk, (texts.find_names(path, chunk)), { parts_of = parts_of, library = library }).parts or false
			for _, record in pairs(parts and parts.records or {}) do
				-- It would keep the whole tree.
				record.node = nil
			end
			known = { hash, parts }
			pause()
		end
		if not new_parts[path] or new_parts[path] ~= known then
			if parts_count >= MOST_PARTS then
				new_parts, old_parts, parts_count = {}, new_parts, 0
			end
			new_parts[path], parts_count = known, parts_count + 1
		end
		return known[2] or nil
	end

	-- opened[path]: the OpenText of now. problems[path] = { state, list }. parsed[path] = { text, hash }: the last one that could be. All only of open texts
	local opened, problems, parsed = {}, {}, {}
	-- views: what is known of a text, the one that was used last first: { path, state, chunk, names, facts?, naming(still?) }
	local views = {}

	-- -> its problems, and a view if needs_view, or nil if it can't be parsed
	local function look(level, path, text, hash, needs_view)
		local state = texts.state_of(path, text, hash)
		local _, current = texts.read(path)
		local is_current = current == hash
		local view
		for index, one in ipairs(views) do
			if one.path == path and one.state == state then
				table.insert(views, 1, table.remove(views, index))
				view = one
				break
			end
		end
		local known, is_known_broken = problems[path], false
		if known and known.state == state then
			known, is_known_broken = known.list, known.is_broken
		else
			known = nil
		end
		if known and (view or not needs_view or is_known_broken) or view and not is_current then
			return known, view
		end
		local list, facts, chunk, names, check, _
		if third_party_and_generated_files.is_third_party_path(repository, path) then
			list, chunk = {}, syntax.parse(text)
			names = chunk and texts.find_names(path, chunk)
		elseif is_typed(path) then
			list, facts, _, check = check_file(level, path, not is_current and { text, hash } or nil, function(at)
				return needs_view or not at and not find_failed(path)
			end)
			chunk = facts and facts.chunk
			names = chunk and { declarations = facts.declarations, requires = (texts.find_names(path, chunk)).requires }
		else
			local problem, errors
			chunk, problem = syntax.parse(text)
			if chunk then
				names, errors = texts.find_names(path, chunk)
				for _, one in ipairs(signatures_below(text, chunk)) do
					errors[#errors + 1] = one
				end
			end
			list = chunk and errors or { problem }
			for _, one in ipairs(list) do
				one.file = path
			end
		end
		if is_current and opened[path] then
			-- One that is known from before without a walk could be parsed as well, and has no other problem than that otherwise.
			local is_broken = not chunk and (needs_view or #list == 1 and not syntax.parse(text))
			problems[path] = { state = state, list = list, is_broken = is_broken }
			parsed[path] = not is_broken and { text, hash } or parsed[path]
		end
		if chunk then
			local file_of = check and check.file_of
			-- What is still true is another thing after each letter, so only the last one is kept.
			local known, known_still, of_still
			view = { path = path, state = state, chunk = chunk, names = names, facts = facts, naming = function(still)
				if still and still ~= known_still then
					known_still, of_still = still, new_naming(path, chunk, names, { facts = facts, file_of = file_of, parts_of = parts_of, library = library, still = still })
				elseif not still and not known then
					known = new_naming(path, chunk, names, { facts = facts, file_of = file_of, parts_of = parts_of, library = library })
				end
				return still and of_still or known
			end }
			for index = #views, 1, -1 do
				if views[index].path == path then
					table.remove(views, index)
				end
			end
			table.insert(views, 1, view)
			views[MOST_VIEWS + 1] = nil
		end
		return list, view
	end

	-- -> naming, still?, source: of a text as it is now, or of what is still true of it; nil if nothing is
	local function naming_of(level, path)
		local text, hash = read(path)
		local _, view = look(level, path, text, hash, true)
		if view then
			return view.naming(), nil, text
		end
		local before = parsed[path]
		if not before then
			return nil
		end
		_, view = look(level, path, before[1], before[2], true)
		if not view then
			return nil
		end
		if not view.still or view.still_hash ~= hash then
			view.still, view.still_hash = still_true(before[1], text, view.chunk, view.names.declarations), hash
		end
		return view.naming(view.still), view.still, before[1]
	end
	-- at_byte: from 0. -> the naming, the occurrence there or nil, still?, source
	local function name_at(level, path, at_byte)
		local naming, still, source = naming_of(level, path)
		local byte = naming and at_byte + 1
		if still then
			byte = still.place_before(byte)
		end
		return naming, byte and naming.at(byte), still, source
	end

	-- What is told ------------------------------------------------------------------------------------------------------
	local function place_of(path, from, to)
		return { relative_path = path, start_byte = from - 1, end_byte = to }
	end
	-- As the places of a problem are bytes, those behind the end of a text are at its end.
	local function told_problem(path, one)
		local text = read(path)
		local message, related = { one.message }, {}
		if one.text then
			message[#message + 1] = one.text
		end
		local function add(place, words)
			related[#related + 1] = { related_location = place_of(place.file or path, place.from, math.max(place.to, place.from - 1)), relation_description = words or "here" }
		end
		for _, place in ipairs(one.places or {}) do
			add(place, place.text)
		end
		for _, place in ipairs(one.repeated_at or {}) do
			add(place, "also here")
		end
		if one.help then
			message[#message + 1] = "help: " .. one.help
		end
		local from = math.min(one.from, #text + 1)
		return { start_byte = from - 1, end_byte = math.max(from - 1, math.min(one.to, #text)), diagnostic_severity = "mistake", message = table.concat(message, "\n"),
			related_locations = #related > 0 and related or nil, list_fixes = function(told)
				local fixes = {}
				if one.fix then
					local changes = {}
					for index, edit in ipairs(one.fix.edits) do
						changes[index] = { relative_path = path, start_byte = edit.from_byte, end_byte = edit.to_byte, new_text = edit.replacement }
					end
					fixes[1] = { title = one.fix.title, file_edits = changes }
				end
				return results.deliver_later(tools, told, results.success(fixes))
			end }
	end

	-- What an annotation says of a name, without the signs of comments.
	local function said_of(path, from, still, source)
		local text = still and source or read(path)
		local parts
		if still then
			parts = still.place_now(from) and views[1].naming(still).parts
		else
			parts = parts_of(path)
		end
		local part = parts and parts.by_from[from]
		if not part or not part.whole_from or still and not (still.place_now(part.whole_from) and still.place_now(part.whole_to)) then
			return nil
		end
		return (text:sub(part.whole_from, part.whole_to):gsub("[\r\n]+%s*%-%-:?%s*", "\n"))
	end
	local function in_lua(text)
		return "```lua\n" .. text .. "\n```"
	end

	local function explain(path, at_byte)
		local naming, one, still, source = name_at(ASKED, path, at_byte)
		if not one then
			return ""
		elseif one.kind == "file" then
			local origin = naming.origins(one)[1]
			return origin and in_lua("-- " .. origin.path) or ""
		end
		local declared = {}
		for _, origin in ipairs(naming.origins(one)) do
			declared[#declared + 1] = origin.path == library.path and library.texts[origin.from] or nil
		end
		if #declared > 0 then
			return in_lua(table.concat(declared, "\n"))
		end
		local found = naming.type(one)
		if found then
			local text = describe(found)
			if still then
				local before = views[1].naming()
				local type_before = before.type(before.at(one.from))
				if not type_before or describe(type_before) ~= text then
					return ""
				end
			end
			return in_lua(one.name .. ": " .. text)
		elseif one.in_annotation then
			local origins = naming.origins(one)
			local is_own = #origins == 1 and origins[1].path == path
			local said = #origins == 1 and said_of(origins[1].path, origins[1].from, is_own and still or nil, source)
			return said and in_lua(said) or ""
		end
		return ""
	end

	-- For a place without origins: an empty list would say that there is no such place, which is only true if there is no name.
	local function none_for(path, naming, one, still)
		if not naming or still then
			return { discriminator = "not now", error_message = path .. " can't be read as it is now, and nothing certain is known about this place", retry_after_ms = nil }
		end
		return one and results.failed("nobody knows where '" .. one.name .. "' comes from") or results.success({})
	end
	local function find_definitions(path, at_byte)
		local naming, one, still = name_at(ASKED, path, at_byte)
		local places, origins = {}, one and naming.origins(one) or {}
		if #origins == 0 then
			return none_for(path, naming, one, still)
		end
		for _, origin in ipairs(origins) do
			local from, to = origin.from, origin.to
			if still and origin.path == path and to >= from then
				from, to = still.place_now(from), still.place_now(to)
				if not from or not to then
					return none_for(path, naming, one, still)
				end
			end
			places[#places + 1] = place_of(origin.path, from, to)
		end
		return results.success(places)
	end

	-- Uses --------------------------------------------------------------------------------------------------------------
	-- What the fields of the values in a file are, which only the types say, is kept as a list: for each its bytes, its name and its origins. Those in other
	-- files are { path, key } of naming.lua's parts, which stays when other lines of that file change, or if that isn't enough { path, first byte, hash }.
	-- by_state[path] = { state, list }: for files that have no result in the store
	local by_state = {}
	local function list_fields(path, naming)
		local list = {}
		for _, one in ipairs(naming.list()) do
			if one.kind == "field" and not one.in_annotation then
				local origins = {}
				for index, origin in ipairs(naming.origins(one)) do
					if origin.path == path then
						origins[index] = { "", origin.from }
					else
						local parts = parts_of(origin.path)
						local part = parts and parts.by_from[origin.from]
						local _, hash = texts.read(origin.path)
						origins[index] = part and part.is_only and { origin.path, part.key } or { origin.path, origin.from, hash }
					end
				end
				list[#list + 1] = { one.from, one.to, one.name, origins }
				pause()
			end
		end
		return list
	end
	-- { [path] = { [key] = first byte } } of the parts that are the only ones with their key
	local by_key = {}
	local function place_of_key(path, key)
		local parts = parts_of(path)
		if not parts then
			return nil
		end
		local known = by_key[path]
		if not known or known[1] ~= parts then
			known = { parts, {} }
			for from, part in pairs(parts.by_from) do
				if part.is_only then
					known[2][part.key] = from
				end
			end
			by_key[path] = known
		end
		return known[2][key]
	end
	-- Whether one of these origins is a target, or nil if a file isn't as it was, so that it isn't known. targets: { [path .. " " .. first byte] = true }
	local function leads_to(path, origins, targets)
		local found = false
		for _, origin in ipairs(origins) do
			local other, from = origin[1] == "" and path or origin[1], origin[2]
			if origin[3] then
				local _, hash = texts.read(other)
				if hash ~= origin[3] then
					return nil
				end
			elseif type(from) == "string" then
				from = place_of_key(other, from)
				if not from then
					return nil
				end
			end
			found = found or targets[other .. " " .. from] or false
		end
		return found
	end
	-- The fields of `list` with this name that lead to a target, or nil if the list is out of date.
	local function fields_to(path, list, name, targets)
		local found = {}
		for _, one in ipairs(list or {}) do
			if one[3] == name then
				local leads = leads_to(path, one[4], targets)
				if leads == nil then
					return nil
				end
				found[#found + 1] = leads and place_of(path, one[1], one[2]) or nil
			end
		end
		return list and found
	end

	local function is_of(origins, targets)
		for _, origin in ipairs(origins) do
			if targets[origin.path .. " " .. origin.from] then
				return true
			end
		end
		return false
	end
	-- Adds the uses in one file. -> why it isn't known which there are, or nil
	local function add_uses(places, path, name, targets)
		local text = read(path)
		local chunk = syntax.parse(text)
		pause()
		if not chunk then
			local naming, still = nil, nil
			if opened[path] then
				naming, still = naming_of(USES, path)
			end
			local why = path .. " can't be read as it is now, so nobody knows what is used there"
			if not still or still.has(name) then
				return why
			end
			for _, one in ipairs(naming.list()) do
				if one.name == name and one.kind ~= "file" and one.kind ~= "global" then
					local origins = naming.origins(one)
					local from, to = still.place_now(one.from), still.place_now(one.to)
					if #origins == 0 or not from or not to then
						return why
					elseif is_of(origins, targets) then
						places[#places + 1] = place_of(path, from, to)
					end
				end
			end
			return nil
		end
		local naming = new_naming(path, chunk, (texts.find_names(path, chunk)), { parts_of = parts_of, library = library })
		-- Without types, those that have none are left.
		local needs_types = false
		for _, one in ipairs(naming.list()) do
			if one.name == name and one.kind ~= "file" and one.kind ~= "global" then
				local origins = naming.origins(one)
				if is_of(origins, targets) and not (one.kind == "field" and one.above.type == "Item" and not one.in_annotation) then
					places[#places + 1] = place_of(path, one.from, one.to)
				elseif one.kind == "field" and not one.in_annotation then
					needs_types = needs_types or #origins == 0 or one.above.type == "Item"
				end
			end
		end
		pause()
		if not needs_types or not is_typed(path) then
			return nil
		end
		local state = texts.reach(path).state
		local found = by_state[path] and by_state[path].state == state and fields_to(path, by_state[path].list, name, targets) or nil
		if not found then
			local _, facts, at, check = check_file(USES, path, nil, function(at)
				found = at and fields_to(path, cache.get(cache.beside(at, "uses")), name, targets)
				return not found
			end)
			if not found and facts then
				local whole = new_naming(path, facts.chunk, (texts.find_names(path, facts.chunk)), { facts = facts, file_of = check.file_of, parts_of = parts_of, library = library })
				local list = list_fields(path, whole)
				if at then
					cache.put(cache.beside(at, "uses"), list)
				else
					by_state[path] = { state = state, list = list }
				end
				found = fields_to(path, list, name, targets)
			end
		end
		local seen = {}
		for _, one in ipairs(places) do
			seen[one.relative_path .. " " .. one.start_byte] = true
		end
		for _, one in ipairs(found or {}) do
			if not seen[path .. " " .. one.start_byte] then
				places[#places + 1] = one
			end
		end
		return nil
	end

	local function find_uses(path, at_byte)
		local naming, one, still = name_at(USES, path, at_byte)
		local origins = one and naming.origins(one) or {}
		-- Those of the library aren't looked for: any file can have some.
		if #origins == 0 or origins[1].path == library.path then
			return none_for(path, naming, one, still)
		end
		-- is_own: whether no other file can name it
		local places, targets, wanted, is_own = {}, {}, {}, one.kind == "local" or one.kind == "type"
		for _, origin in ipairs(origins) do
			-- Of a text that can't be parsed, these are the places in its last version that could be, as naming_of has them.
			targets[origin.path .. " " .. origin.from] = true
			wanted[origin.path] = true
			local parts = still and origin.path == path and naming.parts or parts_of(origin.path)
			is_own = is_own and not (parts and parts.by_from[origin.from])
		end
		if still and wanted[path] and not is_own then
			return { discriminator = "not now", error_message = path .. " can't be read as it is now, so nobody knows what others use of it", retry_after_ms = nil }
		end
		local name = one.name
		local function look_in(other)
			pause()
			if one.kind == "file" then
				if texts.requires(other)[origins[1].path] then
					local chunk = syntax.parse((read(other)))
					if not chunk then
						return other .. " can't be read as it is now, so nobody knows what is used there"
					end
					for _, use in ipairs(new_naming(other, chunk, (texts.find_names(other, chunk)), { parts_of = parts_of, library = library }).list()) do
						if use.kind == "file" and texts.resolve(other, use.name) == origins[1].path then
							places[#places + 1] = place_of(other, use.from, use.to)
						end
					end
				end
				return nil
			end
			if not wanted[other] then
				local text = read(other)
				if not text:find(name, 1, true) then
					return nil
				end
				local files, is_near = texts.reach(other).files, false
				for file in pairs(wanted) do
					is_near = is_near or files[file] or false
				end
				if not is_near then
					return nil
				end
			end
			return add_uses(places, other, name, targets)
		end
		for _, other in ipairs(is_own and { path } or texts.paths()) do
			local why = not third_party_and_generated_files.is_third_party_path(repository, other) and look_in(other) or nil
			if why then
				return { discriminator = "not now", error_message = why, retry_after_ms = nil }
			end
		end
		table.sort(places, function(a, b)
			if a.relative_path ~= b.relative_path then
				return a.relative_path < b.relative_path
			end
			return a.start_byte < b.start_byte
		end)
		return results.success(places)
	end

	-- The interface -----------------------------------------------------------------------------------------------------
	-- The text that somebody changed or asked about last.
	local current
	local is_closed = false
	local open_text
	local function later(told, result)
		return results.deliver_later(tools, told, result)
	end
	local CHANGED = results.failed("this text was changed or closed since")

	function open_text(path, content)
		local own
		local function is_current()
			return opened[path] == own
		end
		-- Of a text that was changed before it was the turn of the question, nothing is told.
		local function ask(level, told, body)
			if not is_current() then
				return later(told, CHANGED)
			end
			return run(level, told, function()
				if not is_current() then
					return CHANGED
				end
				return body()
			end)
		end
		local function change(new, told)
			if not is_current() then
				return later(told, CHANGED)
			end
			current = path
			texts.open(path, new)
			return later(told, results.success(open_text(path, new)))
		end
		own = { relative_path = path, content = content, list_problems = function(told)
			return ask(path == current and ASKED or PROBLEMS, told, function()
				local text, hash = read(path)
				local list = look(path == current and ASKED or PROBLEMS, path, text, hash, false)
				local all = {}
				for index, one in ipairs(list) do
					all[index] = told_problem(path, one)
				end
				return results.success(all)
			end)
		end, replace_content = change, apply_text_edits = function(edits, told)
			local changes = {}
			for index, one in ipairs(edits) do
				changes[index] = { relative_path = path, start_byte = one.start_byte, end_byte = one.end_byte, new_text = one.new_text }
			end
			local new, why = helpers.apply_file_edits(content, path, changes)
			if not new then
				return later(told, results.failed(why))
			end
			return change(new, told)
		end, close = function(told)
			if is_current() then
				opened[path], problems[path], parsed[path] = nil, nil, nil
				texts.close(path)
			end
			return later(told, results.success_without_value)
		end, find_definitions = function(at_byte, told)
			return ask(ASKED, told, function()
				return find_definitions(path, at_byte)
			end)
		end, find_references = function(at_byte, told)
			return ask(USES, told, function()
				return find_uses(path, at_byte)
			end)
		end, explain = function(at_byte, told)
			return ask(ASKED, told, function()
				return results.success(explain(path, at_byte))
			end)
		end }
		opened[path] = own
		return own
	end

	return { open = function(new, told)
		if is_closed then
			return later(told, results.failed("it's closed"))
		elseif not new.relative_path:find("%.lua$") then
			return later(told, results.failed(new.relative_path .. " isn't a Lua file"))
		elseif opened[new.relative_path] then
			return later(told, results.failed(new.relative_path .. " is open already"))
		end
		texts.open(new.relative_path, new.content)
		current = new.relative_path
		return later(told, results.success(open_text(new.relative_path, new.content)))
	end, close = function(told)
		is_closed = true
		for path in pairs(opened) do
			texts.close(path)
		end
		opened, problems, parsed, views, sessions = {}, {}, {}, {}, {}
		return later(told, results.success_without_value)
	end }, texts
end
