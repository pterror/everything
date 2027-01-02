-- Notes in our own store (object_store.store, docs/store.md): each is a thing, and so is each property, tag and file, so that all else that is in the store can lead to them and say something about them.
--
--   own.open({ markdown_parser, markdown_serializer, tools, clock, name, store }) -> a notebook.Notebook. store: of one author, whom the changes are by. Somebody else has to call its manager's process_pending_work (object_store.open_store)
--
-- A note: kind "note", title, text; day: "2026-12-26" for the note of a day, which has the same id wherever it's made. The text is Markdown, with these beside what documents.markdown knows:
--   [text](note:ID#^name), ![](file:ID): a link by the id of the thing; with "!" it's seen there. [text](title:Name): to a note that isn't there yet
--   " ^name" at the end of a paragraph, an item or a heading: what a link calls it. #tag, ==highlighted==, %%a comment%%
-- "tagged" links it to its tags, things of the kind "tag" as collections.store_collection has them. Any other property is a part of it (`of`), of the kind "property" with name, and text, number, flag or time.
-- A file: kind "file" with title and content. Titles needn't be different, and all of it can be taken back in the store as well.
local markdown_interfaces = require("documents.markdown_interfaces")
local by_id = require("notes.id_linked_notes")
local day_names = require("notes.day_names")
local header = require("notes.header")
local keepings = require("notes.notebook_backend")
local kept = require("notes.notebook_implementation")
local notebooks = require("notes.notebook")
local noted = require("notes.markdown")
local obsidian = require("notes.obsidian")
local property = require("search.property")
local results = require("results")
local record_encoding = require("object_store.record_encoding")
local stores = require("object_store.store")

local M = {}

--: local Running = results.Operation
--: local Write = keepings.Write
-- markdown_parser, markdown_serializer: For the syntax M.STORED_NOTES_MARKDOWN_SYNTAX.
--: Options = { markdown_parser = markdown_interfaces.MarkdownParser, markdown_serializer = markdown_interfaces.MarkdownSerializer, tools = results.EventLoop, clock = day_names.Clock, name = String, store = stores.Store }
--: extends(Options, markdown_interfaces.MarkdownParserAndSerializer)

-- How long until it's asked again whether a list is done, as docs/store.md says; and whether anybody has changed something.
local AGAIN_MS, LOOK_MS = 20, 500
-- With more changes at once, all notes are looked at again.
local MOST_CHANGES = 100
local PIECE = 65536
local CHANGED, GONE = keepings.NOTE_CHANGED_SINCE_LOADED_MESSAGE, keepings.NOTE_NO_LONGER_EXISTS_MESSAGE
local TAG = property.names.tag

M.STORED_NOTES_MARKDOWN_SYNTAX = noted.create_syntax_rules({ noted.comment_block }, { noted.block_name, noted.highlight("=="), noted.comment, noted.tag(obsidian.take_tag) }, obsidian.OWN, true)

local function key_of(address)
	--: is(address, String)
	--: returns(Optional(String))
	return address:match("^note:(%x+)$") or address:match("^file:(%x+)$")
end

function M.open(options)
	--: is(options, Options)
	--: returns(notebooks.Notebook)
	local tools, store = options.tools, options.store

	local function there(id)
		--: is(id, String)
		--: returns(Optional(stores.StoredObject))
		local thing = store.find_object(id)
		if not thing or thing.is_deleted() then return nil end
		return thing
	end
	local function said_by(part)
		--: is(part, stores.StoredObject)
		--: returns(Optional(property.Property))
		local name, text, number, time, flag = part.text("name"), part.text("text"), part.number("number"), part.number("time"), part.flag("flag")
		if part.text("kind") ~= "property" or not name then return nil
		elseif text then return { discriminator = "text", name = name, text = text }
		elseif number then return { discriminator = "number", name = name, number = number }
		elseif time then return { discriminator = "time", name = name, unix_seconds = time }
		elseif flag ~= nil then return { discriminator = "yes or no", name = name, is_true = flag }
		else return nil end
	end
	-- All that is said about a note, as one text.
	local function content_of(thing)
		--: is(thing, stores.StoredObject)
		--: returns(String)
		local all, day = { property.create_title_property(thing.text("title") or "") }, thing.text("day")
		--: is(all, List(property.Property))
		if day then all[2] = { discriminator = "text", name = by_id.names.day, text = day } end
		for _, tag in ipairs(thing.links("tagged")) do
			local title = tag.text("title")
			if title and not tag.is_deleted() then all[#all + 1] = property.create_tag_property(title) end
		end
		for _, part in ipairs(thing.list_child_objects()) do
			local one = said_by(part)
			if one then all[#all + 1] = one end
		end
		return header.serialize_note(all, thing.text("text") or "")
	end

	-- Within a change.
	local function put(thing, content)
		--: is(thing, stores.StoredObject); is(content, String)
		--: returns()
		local said, body_from = header.read(content)
		local function set(field, value)
			--: is(field, String); is(value, Optional(record_encoding.PlainPropertyValue))
			--: returns()
			if thing.text(field) ~= value then thing.set(field, value) end
		end
		if thing.text("kind") ~= "note" then thing.set("kind", "note") end
		set("title", header.title(said))
		set("text", content:sub(body_from + 1))
		local wanted = {}
		--: is(wanted, Map(String, property.Property))
		-- Two devices that say the same say it once.
		for _, one in ipairs(said) do if one.name ~= header.name then wanted[header.serialize_note({ one }, "")] = one end end
		for _, tag in ipairs(thing.links("tagged")) do
			local own = header.serialize_note({ property.create_tag_property(tag.text("title") or "") }, "")
			if wanted[own] and not tag.is_deleted() then wanted[own] = nil else thing.remove_link("tagged", tag) end
		end
		for _, part in ipairs(thing.list_child_objects()) do
			local one = said_by(part)
			local own = one and header.serialize_note({ one }, "")
			if own and wanted[own] then wanted[own] = nil elseif own then part.delete() end
		end
		local day = nil
		--: is(day, Optional(String))
		for own, one in pairs(wanted) do
			if one.name == by_id.names.day and one.discriminator == "text" then day = one.text
			elseif one.name == TAG and one.discriminator == "text" then
				local tag = store.get_named_object("tag " .. one.text)
				if tag.is_deleted() then tag.restore() end
				if tag.text("title") ~= one.text then
					tag.set("kind", "tag")
					tag.set("title", one.text)
				end
				thing.add_object_link("tagged", tag, "")
			else
				local part = store.get_named_object("property of " .. thing.id .. " " .. own)
				if part.is_deleted() then part.restore() end
				part.set_link("of", thing)
				part.set("kind", "property")
				part.set("name", one.name)
				if one.discriminator == "text" then part.set("text", one.text) elseif one.discriminator == "number" then part.set("number", one.number) elseif one.discriminator == "time" then part.set("time", one.unix_seconds) else part.set("flag", one.is_true) end
			end
		end
		set("day", day)
	end

	-- do_it: writes, or says why it can't, and then it has written nothing. It runs when nobody else writes, perhaps again from its beginning.
	local function change(words, do_it, told, next_)
		--: is(words, String); is(do_it, Function({}, { Optional(String) })); is(told, Function({ results.ErrorResult }, {})); is(next_, Function({}, {}))
		--: returns(Running)
		local problem, is_over = nil, false
		--: is(problem, Optional(String))
		local function ended(why)
			--: is(why, Optional(String))
			if is_over then return end
			is_over = true
			tools.schedule(function()
				local trouble = problem or why
				if trouble then told(results.failed(trouble)) else next_() end
			end, tools.now_ms())
		end
		--: is(ended, stores.CompletionCallback)
		if store.change({ words }, function() problem = do_it() end, ended) then ended(nil) end
		return { cancel = function() end }
	end

	local function write_all(changes, told)
		--: is(changes, List(Write)); is(told, results.ResultCallback(List(keepings.Wrote)))
		--: returns(Running)
		local keys, words = {}, "changed notes"
		--: is(keys, List(keepings.Wrote))
		local first = changes[1]
		if first and #changes == 1 then
			local said = header.read(first.after or first.before or "")
			words = (not first.before and "added " or not first.after and "removed " or "changed ") .. header.title(said)
		end
		return change(words, function()
			keys = {}
			local things = {}
			--: is(things, List(stores.StoredObject))
			for i, one in ipairs(changes) do
				local key, day = one.key, nil
				--: is(day, Optional(String))
				if key then day = key:match("^day (.*)$") end
				-- That of a day is the same thing everywhere.
				local thing = day and store.get_named_object("note of the day " .. day) or key and store.find_object(key) or nil
				local is_there = thing ~= nil and not thing.is_deleted() and thing.text("kind") == "note"
				if one.before then
					if not thing or not is_there then return GONE end
					if content_of(thing) ~= one.before then return CHANGED end
				elseif is_there then return "it already exists"
				elseif not thing then
					if key then return "there never was such a note" end
					thing = store.create_object()
				end
				if thing then things[i] = thing end
			end
			for i, one in ipairs(changes) do
				local thing, after = things[i], one.after
				if thing and after then
					if thing.is_deleted() then thing.restore() end
					put(thing, after)
					keys[i] = keepings.create_write_result(thing.id)
				elseif thing then
					thing.delete()
					keys[i] = keepings.create_write_result("")
				end
			end
			return nil
		end, told, function() told(results.success(keys)) end)
	end

	local function read_file(id)
		--: is(id, String)
		--: returns(Function({ results.ResultCallback(String) }, { Running }))
		return function(told)
			--: is(told, results.ResultCallback(String))
			local steps, pieces, count = results.create_operation_sequence(), {}, 0
			--: is(pieces, List(String))
			local function go_on()
				--: returns()
				local thing = there(id)
				local content = thing and thing.content("content")
				if steps.is_canceled() then return told({ discriminator = "stopped" }) end
				if not content then return told(results.failed(GONE)) end
				local piece, why = content.read(count, PIECE)
				if not piece then return told(results.failed(why or "it can't be read")) end
				pieces[#pieces + 1] = piece
				count = count + #piece
				if #piece < PIECE then return told(results.success(table.concat(pieces))) end
				tools.schedule(go_on, tools.now_ms())
			end
			tools.schedule(go_on, tools.now_ms())
			return steps.operation
		end
	end

	local function listed_as(id)
		--: is(id, String)
		--: returns(Optional(keepings.Listed))
		local thing = there(id)
		local kind = thing and thing.text("kind")
		if thing and kind == "note" then
			local content = content_of(thing)
			return { key = id, is_note = true, version = content, read = function(heard) return results.deliver_later(tools, heard, results.success(content)) end }
		elseif thing and kind == "file" and thing.content("content") then return { key = id, is_note = false, version = "", name = thing.text("title"), read = read_file(id) } end
		return nil
	end
	local function list(told)
		--: is(told, results.ResultCallback(List(keepings.Listed)))
		--: returns(Running)
		local steps, notes, others = results.create_operation_sequence(), store.find_objects({ object_type = "note" }), store.find_objects({ object_type = "file" })
		local function look()
			--: returns()
			if steps.is_canceled() then return told({ discriminator = "stopped" }) end
			if not notes.is_complete() or not others.is_complete() then return tools.schedule(look, tools.now_ms() + AGAIN_MS) end
			local all = {}
			--: is(all, List(keepings.Listed))
			for _, ids in ipairs({ notes.ids(), others.ids() }) do for _, id in ipairs(ids) do all[#all + 1] = listed_as(id) end end
			told(results.success(all))
		end
		tools.schedule(look, tools.now_ms())
		return steps.operation
	end

	-- The notes and files that these changes were about, or nil if it can be any, as a tag that is called differently is so on each note that has it.
	local function changed_since(change, newest)
		--: is(change, Number); is(newest, Number)
		--: returns(Optional(List(String)))
		local keys, seen = {}, {}
		--: is(keys, List(String)); is(seen, Set(String))
		if newest - change > MOST_CHANGES then return nil end
		for _, entry in ipairs(store.log(nil, MOST_CHANGES)) do
			if entry.change_number <= change then break end
			for _, id in ipairs(entry.list_changed_object_ids()) do
				local thing = store.find_object(id)
				local kind = thing and thing.text("kind")
				if not thing or not kind or kind == "tag" then return nil end
				if kind == "property" then
					thing = thing.link("of")
					if not thing then return nil end
				elseif kind ~= "note" and kind ~= "file" then continue end
				if not seen[thing.id] then keys[#keys + 1], seen[thing.id] = thing.id, true end
			end
		end
		return keys
	end

	local keeping = { find_one = function(id, told) return results.deliver_later(tools, told, results.success(listed_as(id))) end, list = list, write = function(one, told)
		return write_all({ one }, function(done) if done.discriminator == "done" then told(results.success(done.value[1] or keepings.create_write_result(""))) else told(done) end end)
	end, write_all = write_all, add_file = function(file, told)
		--: is(file, notebooks.NewFile); is(told, results.ResultCallback(String))
		local coming, why = store.create_incoming_content()
		if not coming then return results.deliver_later(tools, told, results.failed(why or "it can't be saved in the store")) end
		local ok, trouble = coming.write(file.content)
		if not ok then
			coming.cancel()
			return results.deliver_later(tools, told, results.failed(trouble or "it can't be saved in the store"))
		end
		coming.finish(function(content, no)
			if not content then return told(results.failed(no or "it can't be saved in the store")) end
			local id = ""
			change("added " .. file.name, function()
				local thing = store.create_object()
				thing.set("kind", "file")
				thing.set("title", file.name)
				thing.set_content("content", content)
				id = thing.id
				return nil
			end, told, function() told(results.success(id)) end)
		end)
		return { cancel = function() end }
	end, follow = function(tell)
		--: is(tell, Function({ Optional(String) }, {}))
		local is_over, last = false, store.log(nil, 1)[1]
		local function look()
			--: returns()
			if is_over then return end
			local now = store.log(nil, 1)[1]
			if (now and now.change_number) ~= (last and last.change_number) then
				local keys = now and last and changed_since(last.change_number, now.change_number) or nil
				last = now
				if keys then for _, key in ipairs(keys) do tell(key) end else tell(nil) end
			end
			tools.schedule(look, tools.now_ms() + LOOK_MS)
		end
		tools.schedule(look, tools.now_ms() + LOOK_MS)
		return { cancel = function() is_over = true end }
	end } --: is(keeping, keepings.Keeping)

	local scheme = { written = function(key, is_file) return (is_file and "file:" or "note:") .. key end, read = key_of, nothing = function(title) return "title:" .. noted.encoded(title):gsub("#", "%%23") end, title_in = function(address)
		local title = address:match("^title:(.+)$")
		return title and noted.decoded(title)
	end } --: is(scheme, by_id.Scheme)
	return kept({ tools = tools, name = options.name, keeping = keeping, notation = by_id.notation({ markdown_parser = options.markdown_parser, markdown_serializer = options.markdown_serializer, clock = options.clock, scheme = scheme, take_tag = obsidian.take_tag, headings = nil, has_parts = true, can_have = function() return nil end, only_one = {}, always = {}, shows_notes = true, has_days = true, to_dos = false }), unfinished = nil })
end

return M
