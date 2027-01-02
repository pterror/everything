-- The notes that a Joplin has which runs on this computer (https://joplinapp.org), by its data API: joplinapp.org/help/api/references/rest_api, data/net/joplin.json. So its sync, its history
-- and its trash go on as usual. Joplin has to be running: if it isn't, everything is "not now".
--
--   joplin.open({ markdown_parser, markdown_serializer, tools, clock, name, connection, folder, poll_ms, unfinished }, told): tells the notebook.Notebook
--     connection: with joplin.sign(token) as net.routes' sign. The token is what Joplin shows once its web clipper is switched on
--     folder: where new notes go, by its path "a/b". nil: the first one there is, or else "Inbox". unfinished: as in notes.notebook_implementation
--
-- A note is in exactly one folder. Beside that and its tags, which are in small letters, it has an author and a source_url, and it can be a task as a whole, due at a time (notes.id_linked_notes).
-- Links lead to notes and headings. The API can't change a note only if it's still the same, so it's looked at right before, and right after in the list of what was changed; if somebody else was in between, that's told
-- as unclear. What was there before may be in Joplin's own history of the note then, which has a version every few minutes, unless that's switched off.
-- Left out: encrypted notes that Joplin couldn't read yet, and those in HTML. Copies that its sync made of two versions are told with "conflict".
local markdown_interfaces = require("documents.markdown_interfaces")
local by_id = require("notes.id_linked_notes")
local day_names = require("notes.day_names")
local header = require("notes.header")
local http = require("net.http")
local keepings = require("notes.notebook_backend")
local kept = require("notes.notebook_implementation")
--: local markdown = require("documents.markdown")
local notebooks = require("notes.notebook")
local noted = require("notes.markdown")
local outcomes = require("services.results_from_responses")
local property = require("search.property")
local json = require("web.json")
local results = require("results")
local service = require("services.joplin")
local services = require("net.service")

local M = {}

--: local Running = results.Operation
--: local Write = keepings.Write
-- markdown_parser, markdown_serializer: For the syntax M.JOPLIN_MARKDOWN_SYNTAX.
--: Options = { markdown_parser = markdown_interfaces.MarkdownParser, markdown_serializer = markdown_interfaces.MarkdownSerializer, tools = results.EventLoop, clock = day_names.Clock, name = String, connection = services.Connection, folder = Optional(String), poll_ms = Number, unfinished = Optional(kept.Unfinished) }
--: extends(Options, markdown_interfaces.MarkdownParserAndSerializer)
--: Folders = { by_id = Map(String, service.Folder), first = Optional(String) }

local MOST = 100
local FIELDS = "id,parent_id,title,body,author,source_url,is_todo,todo_due,todo_completed,updated_time,deleted_time,is_conflict,markup_language,encryption_applied"
local WITHOUT_BODY = FIELDS:gsub("body,", "")
local CHANGED, GONE = keepings.NOTE_CHANGED_SINCE_LOADED_MESSAGE, keepings.NOTE_NO_LONGER_EXISTS_MESSAGE
-- How often, and how long after each other, it's asked what was changed.
local TIMES, AGAIN_MS = 100, 20
-- One changed twice between looking before and after was changed by somebody else, too.
local BOTH = "this note was also changed elsewhere at the same time. One of the two versions may be lost, or only be in Joplin's note history"
local TAG, FOLDER, CONFLICT = property.names.tag, notebooks.names.folder, "conflict"

function M.sign(token)
	--: is(token, String)
	--: returns(Function({ http.ClientRequest, List(List(String)) }, { Optional(http.ClientRequest), Optional(String) }))
	return function(request)
		local target = request.target .. (request.target:find("?", 1, true) and "&" or "?") .. "token=" .. noted.encoded(token)
		return { method = request.method, target = target, headers = request.headers, body = request.body, idle_timeout_ms = request.idle_timeout_ms }, nil
	end
end

-- As markdown-it-anchor and Joplin's uslug make it. Not so: other forms of a letter aren't made the same (NFKC), and neither "(c)" nor "a--b" is a sign of its own first.
local function slug(text)
	--: is(text, String)
	--: returns(String)
	local said = keepings.folded(text):gsub("\194\160", " "):gsub("\226\128[\128-\191]", ""):gsub("[%z\1-\31!-,./:-@%[%]\\%^`{-}]", "")
	return (said:gsub("^%s+", ""):gsub("%s+$", ""):gsub("[%s%-]+", "-"))
end

local OWN = { serialize_mark = noted.delimiters_from_mark, escape_syntax_characters = function(text)
	return (text:gsub("==", "\\=\\="))
end } --: is(OWN, markdown.MarkdownSerializerExtension)
M.JOPLIN_MARKDOWN_SYNTAX = noted.create_syntax_rules({}, { noted.highlight("==") }, OWN, true)

local function yes(number)
	--: is(number, Optional(Number))
	--: returns(Boolean)
	return number ~= nil and number ~= 0
end

local function path_of(folders, id)
	--: is(folders, Folders); is(id, String)
	--: returns(String)
	local names, at = {}, folders.by_id[id]
	--: is(names, List(String))
	while at and #names < 100 do
		table.insert(names, 1, at.title or "")
		at = folders.by_id[at.parent_id or ""]
	end
	return table.concat(names, "/")
end
local function content_of(note, tags, folders)
	--: is(note, service.Note); is(tags, List(String)); is(folders, Folders)
	--: returns(String)
	local all, due, done = { property.create_title_property(note.title or "") }, note.todo_due, note.todo_completed
	--: is(all, List(property.Property))
	local folder = path_of(folders, note.parent_id or "")
	if folder ~= "" then all[#all + 1] = { discriminator = "text", name = FOLDER, text = folder } end
	for _, tag in ipairs(tags) do all[#all + 1] = property.create_tag_property(tag) end
	for name, value in pairs({ author = note.author or "", source_url = note.source_url or "" }) do if value ~= "" then all[#all + 1] = { discriminator = "text", name = name, text = value } end end
	if yes(note.is_todo) then all[#all + 1] = { discriminator = "yes or no", name = by_id.names.is_to_do, is_true = true } end
	if due and due ~= 0 then all[#all + 1] = { discriminator = "time", name = by_id.names.due, unix_seconds = due / 1000 } end
	if done and done ~= 0 then all[#all + 1] = { discriminator = "time", name = by_id.names.done_at, unix_seconds = done / 1000 } end
	if yes(note.is_conflict) then all[#all + 1] = { discriminator = "yes or no", name = CONFLICT, is_true = true } end
	return header.serialize_note(all, note.body or "")
end

function M.open(options, told)
	--: is(options, Options); is(told, results.ResultCallback(notebooks.Notebook))
	--: returns(Running)
	local tools, connection = options.tools, options.connection

	-- fetch(page, heard): heard(items, has_more)
	local function all_of(steps, fail, fetch, next_)
		--: is(steps, results.OperationSequence); is(fail, Function({ results.ErrorResult }, {})); is(fetch, Function({ Number, Function({ List(T), Boolean }, {}) }, { Running })); is(next_, Function({ List(T) }, {}))
		--: returns()
		local all, page = {}, 0
		--: is(all, List(T))
		local function go_on()
			--: returns()
			page = page + 1
			if steps.is_canceled() then return fail({ discriminator = "stopped" }) end
			steps.set_current_operation(fetch(page, function(items, has_more)
				for _, one in ipairs(items) do all[#all + 1] = one end
				if has_more and #items > 0 then go_on() else next_(all) end
			end))
		end
		go_on()
	end
	local function list_folders(steps, fail, next_)
		--: is(steps, results.OperationSequence); is(fail, Function({ results.ErrorResult }, {})); is(next_, Function({ Folders }, {}))
		--: returns()
		all_of(steps, fail, function(page, heard)
			return service.list_folders(connection, { fields = "id,parent_id,title", page = page, limit = MOST, order_by = "title" }, outcomes.create_response_callback(false, fail, function(answer) heard(answer.items, answer.has_more) end))
		end, function(items)
			local folders = { by_id = {}, first = nil } --: is(folders, Folders)
			for _, one in ipairs(items) do
				folders.by_id[one.id or ""] = one
				if (one.parent_id or "") == "" then folders.first = folders.first or one.title end
			end
			next_(folders)
		end)
	end
	-- The names of tags by the ids of notes.
	local function list_tags(steps, fail, next_)
		--: is(steps, results.OperationSequence); is(fail, Function({ results.ErrorResult }, {})); is(next_, Function({ Map(String, List(String)), Map(String, String) }, {}))
		--: returns()
		local of, ids = {}, {}
		--: is(of, Map(String, List(String))); is(ids, Map(String, String))
		all_of(steps, fail, function(page, heard)
			return service.list_tags(connection, { fields = "id,title", page = page, limit = MOST }, outcomes.create_response_callback(false, fail, function(answer) heard(answer.items, answer.has_more) end))
		end, function(tags)
			local at = 0
			local function go_on()
				--: returns()
				at = at + 1
				local tag = tags[at]
				if not tag then return next_(of, ids) end
				local id, title = tag.id or "", tag.title or ""
				ids[title] = id
				all_of(steps, fail, function(page, heard)
					return service.list_notes_with_tag(connection, { id = id, fields = "id", page = page, limit = MOST }, outcomes.create_response_callback(false, fail, function(answer) heard(answer.items, answer.has_more) end))
				end, function(notes)
					for _, note in ipairs(notes) do
						local own = of[note.id or ""] or {}
						own[#own + 1] = title
						of[note.id or ""] = own
					end
					go_on()
				end)
			end
			go_on()
		end)
	end
	-- nil: there is none, or it's in the trash.
	local function look_at(steps, id, fail, next_)
		--: is(steps, results.OperationSequence); is(id, String); is(fail, Function({ results.ErrorResult }, {})); is(next_, Function({ Optional(service.Note), String, Folders }, {}))
		--: returns()
		steps.set_current_operation(service.get_note(connection, { id = id, fields = FIELDS }, function(note, outcome)
			local none = { by_id = {}, first = nil } --: is(none, Folders)
			if not note then
				if outcome.discriminator == "refused" then return next_(nil, "", none) end
				return fail(outcomes.error_result_from_outcome(outcome, false))
			end
			list_folders(steps, fail, function(folders)
				all_of(steps, fail, function(page, heard)
					return service.list_tags_of_note(connection, { id = id, fields = "id,title", page = page, limit = MOST }, outcomes.create_response_callback(false, fail, function(answer) heard(answer.items, answer.has_more) end))
				end, function(tags)
					local names = {}
					--: is(names, List(String))
					for i, tag in ipairs(tags) do names[i] = tag.title or "" end
					next_(note, content_of(note, names, folders), folders)
				end)
			end)
		end))
	end

	local function list(heard)
		--: is(heard, results.ResultCallback(List(keepings.Listed)))
		--: returns(Running)
		local steps = results.create_operation_sequence()
		list_folders(steps, heard, function(folders)
			list_tags(steps, heard, function(tags_of)
				all_of(steps, heard, function(page, next_)
					return service.list_notes(connection, { fields = WITHOUT_BODY, page = page, limit = MOST, order_by = "id", include_conflicts = "1" }, outcomes.create_response_callback(false, heard, function(answer) next_(answer.items, answer.has_more) end))
				end, function(notes)
					all_of(steps, heard, function(page, next_)
						return service.list_resources(connection, { fields = "id,title", page = page, limit = MOST }, outcomes.create_response_callback(false, heard, function(answer) next_(answer.items, answer.has_more) end))
					end, function(resources)
						local all = {}
						--: is(all, List(keepings.Listed))
						for _, note in ipairs(notes) do
							local id = note.id
							if not id or yes(note.encryption_applied) or note.markup_language == 2 then continue end
							-- A tag or a new name of the folder doesn't change the time.
							all[#all + 1] = { key = id, is_note = true, version = ("%.0f "):format(note.updated_time or 0) .. content_of(note, tags_of[id] or {}, folders), name = nil, read = function(told_)
								local own = results.create_operation_sequence()
								look_at(own, id, told_, function(found, content) if found and not yes(found.deleted_time) then told_(results.success(content)) else told_(results.failed(GONE)) end end)
								return own.operation
							end }
						end
						for _, resource in ipairs(resources) do
							local id = resource.id
							if id then all[#all + 1] = { key = id, is_note = false, version = "", name = resource.title, read = function(told_) return service.get_file_of_resource(connection, { id = id }, outcomes.create_response_callback(false, told_, function(bytes) told_(results.success(bytes)) end)) end } end
						end
						heard(results.success(all))
					end)
				end)
			end)
		end)
		return steps.operation
	end

	-- The id of the folder with this path, which is made if there is none.
	local function folder_at(steps, folders, path, fail, next_)
		--: is(steps, results.OperationSequence); is(folders, Folders); is(path, String); is(fail, Function({ results.ErrorResult }, {})); is(next_, Function({ String }, {}))
		--: returns()
		for id in pairs(folders.by_id) do if path_of(folders, id) == path then return next_(id) end end
		local before, name = path:match("^(.*)/([^/]+)$")
		local function add(parent)
			--: is(parent, String)
			--: returns()
			steps.set_current_operation(service.add_folder(connection, { body = { title = name or path, parent_id = parent } }, outcomes.create_response_callback(true, fail, function(folder)
				folders.by_id[folder.id or ""] = folder
				next_(folder.id or "")
			end)))
		end
		if before then
			local go = folder_at
			go(steps, folders, before, fail, add)
		else add("") end
	end

	local function cursor(steps, fail, next_)
		--: is(steps, results.OperationSequence); is(fail, Function({ results.ErrorResult }, {})); is(next_, Function({ String }, {}))
		--: returns()
		steps.set_current_operation(service.list_events(connection, {}, outcomes.create_response_callback(false, fail, function(answer) next_(answer.cursor) end)))
	end

	-- Joplin notes what was changed a moment later, with a number that counts up, and keeps only the last one of each note. So a number that isn't there any more is of a note that was changed twice.
	-- written_at: what Joplin said when it was written: what is noted from then on is that, or came after it.
	local function settle(steps, key, since, written_at, times, fail, next_)
		--: is(steps, results.OperationSequence); is(key, String); is(since, String); is(written_at, Number); is(times, Number); is(fail, Function({ results.ErrorResult }, {})); is(next_, Function({ Boolean }, {}))
		--: returns()
		steps.set_current_operation(service.list_events(connection, { cursor = since }, outcomes.create_response_callback(false, fail, function(answer)
			local expected, is_alone = (tonumber(since) or 0) + 1, true
			for _, one in ipairs(answer.items) do
				if one.id ~= expected then is_alone = false end
				expected = (one.id or 0) + 1
				if one.item_id == key then
					if (one.created_time or 0) >= written_at then return next_(is_alone) end
					is_alone = false
				end
			end
			if times == 0 then return fail({ discriminator = "unclear", error_message = "Joplin didn't confirm the change" }) end
			tools.schedule(function()
				local go = settle
				go(steps, key, since, written_at, times - 1, fail, next_)
			end, tools.now_ms() + AGAIN_MS)
		end)))
	end

	-- fail: nothing was changed. After the first change, what goes wrong is unclear.
	local function put(steps, id, content, was, folders, since, heard)
		--: is(steps, results.OperationSequence); is(id, Optional(String)); is(content, String); is(was, Optional(String)); is(folders, Folders); is(since, String); is(heard, results.ResultCallback(keepings.Wrote))
		--: returns()
		local said, body_from = header.read(content)
		local fields = { title = header.title(said), body = content:sub(body_from + 1), author = "", source_url = "", is_todo = 0, todo_due = 0, todo_completed = 0, deleted_time = 0 } --: is(fields, service.NoteChange)
		local folder = ""
		local wanted, had = {}, {}
		--: is(wanted, Set(String)); is(had, Set(String))
		for _, one in ipairs(said) do
			if one.name == TAG and one.discriminator == "text" then wanted[one.text] = true
			elseif one.name == FOLDER and one.discriminator == "text" then folder = one.text
			elseif one.name == "author" and one.discriminator == "text" then fields.author = one.text
			elseif one.name == "source_url" and one.discriminator == "text" then fields.source_url = one.text
			elseif one.name == by_id.names.is_to_do then fields.is_todo = 1
			elseif one.name == by_id.names.due and one.discriminator == "time" then fields.todo_due = math.floor(one.unix_seconds * 1000 + 0.5)
			elseif one.name == by_id.names.done_at and one.discriminator == "time" then fields.todo_completed = math.floor(one.unix_seconds * 1000 + 0.5)
			else continue end
		end
		for _, one in ipairs(property.list_texts((header.read(was or "")), TAG)) do had[one] = true end
		local function unclear(trouble)
			--: is(trouble, results.ErrorResult)
			--: returns()
			heard({ discriminator = "unclear", error_message = "the note was written, but then an error occurred: " .. results.error_message_from_result(trouble) })
		end
		local function put_tags(key, written_at)
			--: is(key, String); is(written_at, Number)
			--: returns()
			local steps_left = {}
			--: is(steps_left, List({ name = String, is_new = Boolean }))
			for name in pairs(wanted) do if not had[name] then steps_left[#steps_left + 1] = { name = name, is_new = true } end end
			for name in pairs(had) do if not wanted[name] then steps_left[#steps_left + 1] = { name = name, is_new = false } end end
			local function finish()
				--: returns()
				settle(steps, key, since, written_at, TIMES, unclear, function(is_alone)
					if id and not is_alone then heard({ discriminator = "unclear", error_message = BOTH }) else heard(results.success(keepings.create_write_result(key))) end
				end)
			end
			if #steps_left == 0 then return finish() end
			list_tags(steps, unclear, function(_, ids)
				local at = 0
				local function go_on()
					--: returns()
					at = at + 1
					local one = steps_left[at]
					if not one then return finish() end
					local tag = ids[one.name]
					local function done(_, outcome)
						--: is(_, Optional(json.Json)); is(outcome, services.CallOutcome)
						--: returns()
						if outcome.discriminator == "answer" then go_on() else unclear(outcomes.error_result_from_outcome(outcome, true)) end
					end
					if not one.is_new then
						if not tag then return go_on() end
						steps.set_current_operation(service.take_tag_off_note(connection, { id = tag, note_id = key }, done))
					elseif tag then steps.set_current_operation(service.put_tag_on_note(connection, { id = tag, body = { id = key } }, done))
					else
						steps.set_current_operation(service.add_tag(connection, { body = { title = one.name } }, outcomes.create_response_callback(true, unclear, function(new)
							steps.set_current_operation(service.put_tag_on_note(connection, { id = new.id or "", body = { id = key } }, done))
						end)))
					end
				end
				go_on()
			end)
		end
		if folder == "" then return heard(results.failed("notes in Joplin have to be in a folder")) end
		folder_at(steps, folders, folder, heard, function(parent)
			fields.parent_id = parent
			if id then steps.set_current_operation(service.change_note(connection, { id = id, body = fields }, outcomes.create_response_callback(true, heard, function(note) put_tags(id, note.updated_time or 0) end)))
			else steps.set_current_operation(service.add_note(connection, { body = fields }, outcomes.create_response_callback(true, heard, function(note) put_tags(note.id or "", note.updated_time or 0) end))) end
		end)
	end

	local function write(change, heard)
		--: is(change, Write); is(heard, results.ResultCallback(keepings.Wrote))
		--: returns(Running)
		local steps, key, before, after = results.create_operation_sequence(), change.key, change.before, change.after
		cursor(steps, heard, function(since)
			if not key then
				list_folders(steps, heard, function(folders) put(steps, nil, after or "", nil, folders, since, heard) end)
				return
			end
			look_at(steps, key, heard, function(note, content, folders)
				if not note then return heard(results.failed(GONE)) end
				local is_gone = yes(note.deleted_time)
				if before and is_gone then return heard(results.failed(GONE)) end
				if before and content ~= before then return heard(results.failed(CHANGED)) end
				if not before and not is_gone then return heard(results.failed("it already exists")) end
				if after then return put(steps, key, after, content, folders, since, heard) end
				steps.set_current_operation(service.remove_note(connection, { id = key }, function(_, outcome)
					if outcome.discriminator ~= "answer" then return heard(outcomes.error_result_from_outcome(outcome, true)) end
					settle(steps, key, since, 0, TIMES, heard, function() heard(results.success(keepings.create_write_result(""))) end)
				end))
			end)
		end)
		return steps.operation
	end

	local keeping = { list = list, write = write, write_all = nil, add_file = function(file, heard)
		--: is(file, notebooks.NewFile); is(heard, results.ResultCallback(String))
		local props = { discriminator = "object", fields = { title = file.name, filename = file.name } } --: is(props, json.JsonTableValue)
		return service.add_resource(connection, { body = { data = file.content, props = json.serialize(props) } }, outcomes.create_response_callback(true, heard, function(resource) heard(results.success(resource.id or "")) end))
	end, is_heard_late = true, follow = function(tell, fail)
		--: is(tell, Function({ Optional(String) }, {})); is(fail, Function({ results.ErrorResult }, {}))
		local steps, last = results.create_operation_sequence(), nil
		--: is(last, Optional(String))
		local function look()
			--: returns()
			if steps.is_canceled() then return end
			steps.set_current_operation(service.list_events(connection, { cursor = last }, outcomes.create_response_callback(false, function(trouble)
				if trouble.discriminator ~= "not now" then return fail(trouble) end
				tools.schedule(look, tools.now_ms() + options.poll_ms)
			end, function(answer)
				local is_first = last == nil
				last = answer.cursor
				if not is_first and #answer.items > 0 then tell() end
				tools.schedule(look, tools.now_ms() + options.poll_ms)
			end)))
		end
		look()
		return steps.operation
	end } --: is(keeping, keepings.Keeping)

	local scheme = { written = function(key) return ":/" .. key end, read = function(address)
		local id = address:match("^:/(%x+)$")
		return id and #id == 32 and id:lower() or nil
	end, nothing = nil, title_in = nil } --: is(scheme, by_id.Scheme)
	local KINDS = { [TAG] = "text", [FOLDER] = "text", author = "text", source_url = "text", [by_id.names.is_to_do] = "yes or no", [by_id.names.due] = "time", [by_id.names.done_at] = "time" } --: is(KINDS, Map(String, String))
	local steps = results.create_operation_sequence()
	list_folders(steps, told, function(folders)
		local folder = options.folder or folders.first or "Inbox"
		told(results.success(kept({ tools = tools, name = options.name, keeping = keeping, unfinished = options.unfinished, notation = by_id.notation({ markdown_parser = options.markdown_parser, markdown_serializer = options.markdown_serializer, clock = options.clock, scheme = scheme, take_tag = nil, headings = slug, has_parts = true, can_have = function(one)
			if one.name == CONFLICT then return "only Joplin can mark a note as a conflict" end
			local kind = KINDS[one.name]
			if not kind then return "notes in Joplin can't have the property " .. one.name end
			if one.discriminator ~= kind or one.discriminator == "yes or no" and not one.is_true then return ("%s is a %s in Joplin"):format(one.name, kind) end
			if one.discriminator == "text" and (one.text == "" or one.text:find("^%s") or one.text:find("%s$")) then return one.name .. " can't be empty there, or have spaces at the start or end" end
			if one.name == TAG and one.discriminator == "text" and keepings.folded(one.text) ~= one.text then return ("%q can't be a tag in Joplin: tags have to be lowercase"):format(one.text) end
			if one.name == FOLDER and one.discriminator == "text" and (one.text:find("^/") or one.text:find("/$") or one.text:find("//", 1, true)) then return "this isn't a valid folder path" end
			return nil
		end, only_one = { [FOLDER] = true, author = true, source_url = true, [by_id.names.is_to_do] = true, [by_id.names.due] = true, [by_id.names.done_at] = true }, always = { { discriminator = "text", name = FOLDER, text = folder } }, shows_notes = false, has_days = false, to_dos = true }) })))
	end)
	return steps.operation
end

return M
