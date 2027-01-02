-- A Notebook made of a Keeping, which is where the notes are, and a Notation, which is how they're written (notes.notebook_backend). What all notebooks have in common is here:
-- what links here, changes of several notes at once, links that stay whole, undoing, and hearing of what others change.
--
--   kept({ tools, name, keeping, notation, unfinished }) -> a notebook.Notebook
--     unfinished: an Unfinished, or nil: then a change of several notes can stay half done if the program ends in the middle of it. For a Keeping with write_all it's never needed
--   Unfinished: a text that outlives the program, in a place of its own for each notebook: read(told): "" if there is none. write(text, told)
--
-- Notes are read once, and again if whoever keeps them says that there is another version. So everything is asked for by listing all of them, but while somebody follows the notebook: then it's as it was
-- until something else is heard, and then only what was heard of is asked for, if the Keeping can say which one it is.
--
-- What it costs: every note is read and parsed when the notebook is first asked, on the thread that asks, and all of it is kept: the text, the parsed document, links and tasks. Measured with
-- notes of 4 KB: 1,000 take 3.5 s and 0.5 GB, 10,000 over 20 s and 2 GB, about 50 times their size. `find` lists the folder, puts the links of all notes together and makes the plain text of each, every time.
-- That is what links, renaming and undoing need of a notebook. Whoever only wants to find notes asks the files instead (pdog.note_files).
local days = require("times.days")
local documents = require("documents.document")
local nested_markup = require("documents.nested_markup")
local joining = require("documents.text_merge")
local keepings = require("notes.notebook_backend")
local changes = require("search.change_detection")
local distinct_keys = require("search.item_keys")
local notebooks = require("notes.notebook")
local plain = require("object_store.lua_table_text")
local property = require("search.property")
local results = require("results")
local source = require("documents.source_mapped_document")
local sources = require("search.index_source")
local tasks = require("tasks.task")

--: local Running = results.Operation
--: local Nothing = results.NoValue
--: local Head = keepings.Head
--: local Index = keepings.Index
--: local Write = keepings.Write
--: local Note = notebooks.Note
--: local Page = notebooks.Page
local Unfinished = {} --: is_interface(Unfinished)
function Unfinished.read(on_unfinished_change_read)
	--: is(on_unfinished_change_read, results.ResultCallback(String))
	--: returns(Running)
end
function Unfinished.write(unfinished_change_text, on_unfinished_change_written)
	--: is(unfinished_change_text, String)
	--: is(on_unfinished_change_written, results.ResultCallback(Nothing))
	--: returns(Running)
end
--: Options = { tools = results.EventLoop, name = String, keeping = keepings.Keeping, notation = keepings.Notation, unfinished = Optional(Unfinished) }
-- Who a note is stays the same when it gets another key here.
--: Told = { who = String, key = String, content = String }
--: Seen = { version = String, head = Optional(Head) }
-- was: nil for a new one. renamed: what links have to call a block now, by its number among those with a text. is_goal: an edit is about it
--: Item = { was = Optional(Head), key = Optional(String), content = String, read = keepings.Read, is_gone = Boolean, is_goal = Boolean, renamed = Map(Number, String) }

-- How links call a note that has no key yet: this and 12 digits, so that it looks like an id. No id that is made at random begins so.
local NAMELESS = "f00dfeedc0de4a11bead"
local function is_nameless(key)
	--: is(key, Optional(String))
	--: returns(Boolean)
	return key ~= nil and key:sub(1, #NAMELESS) == NAMELESS
end
-- The text that was number `at` when it was told, or else the only one that says the same, as a name for a block can be a text in front of it. Up to to_byte it has to be the same; what is behind that may have links by now.
local function text_there(read, at, text, to_byte)
	--: is(read, keepings.Read); is(at, Number); is(text, String); is(to_byte, Number)
	--: returns(Optional(documents.TextBlock))
	local found, count, start = nil, 0, text:sub(1, to_byte)
	--: is(found, Optional(documents.TextBlock))
	for i, one in ipairs(documents.list_text_blocks(read.document.blocks)) do
		if one.text:sub(1, to_byte) == start then
			if i == at then return one end
			found, count = one, count + 1
		end
	end
	return count == 1 and found or nil
end

local CHANGED, GONE = keepings.NOTE_CHANGED_SINCE_LOADED_MESSAGE, keepings.NOTE_NO_LONGER_EXISTS_MESSAGE
-- So often something is written down again if somebody else has just written there.
local TIMES = 4

-- The block that is in `now` where `wanted` is in `before`: both were read from the same content.
local function twin(before, now, wanted)
	--: is(before, List(documents.DocumentBlock)); is(now, List(documents.DocumentBlock)); is(wanted, documents.DocumentBlock)
	--: returns(Optional(documents.DocumentBlock))
	for i, block in ipairs(before) do
		local other = now[i]
		if not other then return nil end
		if block == wanted then return other end
		local go = twin
		local found = go(documents.list_child_blocks(block), documents.list_child_blocks(other), wanted)
		if found then return found end
	end
	return nil
end

local function by_place(a, b)
	--: is(a, source.SourceEdit); is(b, source.SourceEdit)
	--: returns(Boolean)
	return a.source_start_byte < b.source_start_byte
end
-- edits: of one text, none in another.
local function edited(text, edits)
	--: is(text, String); is(edits, List(source.SourceEdit))
	--: returns(String)
	table.sort(edits, by_place)
	local out, at = {}, 0
	--: is(out, List(String))
	for _, one in ipairs(edits) do
		out[#out + 1] = text:sub(at + 1, one.source_start_byte)
		out[#out + 1] = one.text
		at = one.source_end_byte
	end
	out[#out + 1] = text:sub(at + 1)
	return table.concat(out)
end

local function same_meaning(a, b)
	--: is(a, keepings.Meaning); is(b, keepings.Meaning)
	--: returns(Boolean)
	if a.discriminator == "note" and b.discriminator == "note" then return a.key == b.key and a.part == b.part end
	if a.discriminator == "file" and b.discriminator == "file" then return a.key == b.key end
	if a.discriminator == "address" and b.discriminator == "address" then return a.address == b.address end
	return a.discriminator == b.discriminator
end

-- As a new change that takes these back.
local function reversed(writes, wrote)
	--: is(writes, List(Write)); is(wrote, List(keepings.Wrote))
	--: returns(List(Write))
	local all = {}
	--: is(all, List(Write))
	for i = #writes, 1, -1 do
		local one, now = writes[i], wrote[i]
		if one and now then
			local key = now.key
			local own = { key = key ~= "" and key or one.key, before = one.after and (now.content or one.after), after = one.before, new_key = nil } --: is(own, Write)
			if one.before and one.after and one.key ~= key then own.new_key = one.key end
			all[#all + 1] = own
		end
	end
	return all
end

local function written(writes)
	--: is(writes, List(Write))
	--: returns(String)
	local all = {}
	--: is(all, Map(OneOf(String, Number), plain.SerializableValue))
	for i, one in ipairs(writes) do
		local own = {}
		--: is(own, Map(OneOf(String, Number), plain.SerializableValue))
		local key, before, after, new_key = one.key, one.before, one.after, one.new_key
		if key then own.key = key end
		if before then own.before = before end
		if after then own.after = after end
		if new_key then own.new_key = new_key end
		all[i] = own
	end
	return plain.serialize_value(all)
end
local function read_writes(text)
	--: is(text, String)
	--: returns(Optional(List(Write)))
	local value, all = plain.parse_value(text), {}
	--: is(all, List(Write))
	if type(value) ~= "table" then return nil end
	local function text_of(own)
		--: is(own, Optional(plain.SerializableValue))
		--: returns(Optional(String))
		return type(own) == "string" and own or nil
	end
	local at = 1
	while true do
		local own = value[at]
		if type(own) ~= "table" then return all end
		all[at] = { key = text_of(own.key), before = text_of(own.before), after = text_of(own.after), new_key = text_of(own.new_key) }
		at = at + 1
	end
end

return function(options)
	--: is(options, Options)
	local tools, keeping, notation, unfinished = options.tools, options.keeping, options.notation, options.unfinished
	local seen, whos, keys, count = {}, {}, {}, 0
	--: is(seen, Map(String, Seen)); is(whos, Map(String, String)); is(keys, Map(String, String))
	-- By what has functions, as only that is still itself behind a wrapper: a Page is known by its note, and a NewNote by its blocks.
	local notes_told, files_told = weak_map(), weak_map()
	--: is(notes_told, Map(Note, Told)); is(files_told, Map(notebooks.AttachedFile, String))
	local is_whole = unfinished == nil
	-- How many follow, how often something was heard or written, and what there is, if somebody hears what changes. to_look_at: all in it that may be another by now, and when that was heard.
	local count_following, count_heard, current, to_look_at = 0, 0, nil, {}
	--: is(current, Optional(Index)); is(to_look_at, Map(String, Number))
	-- key: nil: it can be any.
	local function heard_something(key)
		--: is(key, Optional(String))
		--: returns()
		count_heard = count_heard + 1
		if key and current and keeping.find_one then to_look_at[key] = count_heard else current, to_look_at = nil, {} end
	end
	local readers = {}
	--: is(readers, Map(String, Function({ results.ResultCallback(String) }, { Running })))
	local names_of_files = {}
	--: is(names_of_files, Map(String, String))

	local function who_of(key)
		--: is(key, String)
		--: returns(String)
		local known = whos[key]
		if known then return known end
		count = count + 1
		local who = tostring(count)
		whos[key], keys[who] = who, key
		return who
	end
	local function moved(key, new_key)
		--: is(key, String); is(new_key, String)
		--: returns()
		if key == new_key then return end
		local who = who_of(key)
		whos[key], whos[new_key], keys[who] = nil, who, new_key
	end
	local function later(told, result)
		--: is(told, results.ResultCallback(T)); is(result, results.Result(T))
		--: returns(Running)
		return results.deliver_later(tools, told, result)
	end

	-- One after the other, or in one step where that's possible. What was done is taken back if one fails: fail, then. next_(wrote)
	local function write_all(steps, writes, fail_with, go_on_with)
		--: is(steps, results.OperationSequence); is(writes, List(Write)); is(fail_with, Function({ results.ErrorResult }, {})); is(go_on_with, Function({ List(keepings.Wrote) }, {}))
		--: returns()
		local at_once = keeping.write_all
		local function heard_of(wrote)
			--: is(wrote, List(keepings.Wrote))
			--: returns()
			for _, one in ipairs(writes) do for _, key in ipairs({ one.key or "", one.new_key or "" }) do if key ~= "" then heard_something(key) end end end
			for _, one in ipairs(wrote) do if one.key ~= "" then heard_something(one.key) end end
		end
		heard_of({})
		local function next_(done)
			--: is(done, List(keepings.Wrote))
			--: returns()
			heard_of(done)
			go_on_with(done)
		end
		local function fail(trouble)
			--: is(trouble, results.ErrorResult)
			--: returns()
			heard_something(nil)
			fail_with(trouble)
		end
		if at_once and #writes > 0 then
			return steps.set_current_operation(at_once(writes, function(done) if done.discriminator == "done" then next_(done.value) else fail(done) end end))
		end
		local done, at = {}, 0
		--: is(done, List(keepings.Wrote))
		local function clear(after)
			--: is(after, Function({}, {}))
			--: returns()
			if not unfinished or #writes < 2 then return after() end
			-- What is left there is about notes that aren't as it says any more, so it does no harm.
			unfinished.write("", function() after() end)
		end
		local function take_back(trouble)
			--: is(trouble, results.ErrorResult)
			--: returns()
			local left, number = {}, 0
			--: is(left, List(Write))
			local first = {}
			--: is(first, List(Write))
			for i = 1, #done do first[i] = writes[i] end
			left = reversed(first, done)
			local stays = {}
			--: is(stays, List(String))
			local function go_on()
				--: returns()
				number = number + 1
				local one = left[number]
				if one then
					keeping.write(one, function(result)
						if result.discriminator == "done" then return go_on() end
						stays[#stays + 1] = (one.key or "") .. ": " .. results.error_message_from_result(result)
						go_on()
					end)
				elseif #stays > 0 then fail({ discriminator = "unclear", error_message = results.error_message_from_result(trouble) .. ". The changes made before that couldn't be undone: " .. table.concat(stays, "; ") })
				elseif trouble.discriminator == "unclear" then fail(trouble)
				else clear(function() fail(trouble) end) end
			end
			go_on()
		end
		local function go_on()
			--: returns()
			at = at + 1
			local one = writes[at]
			if not one then return clear(function() next_(done) end) end
			if steps.is_canceled() then return take_back({ discriminator = "stopped" }) end
			steps.set_current_operation(keeping.write(one, function(result)
				if result.discriminator ~= "done" then return take_back(result) end
				done[at] = result.value
				go_on()
			end))
		end
		if not unfinished or #writes < 2 then return go_on() end
		steps.set_current_operation(unfinished.write(written(writes), function(result) if result.discriminator == "done" then go_on() else fail(result) end end))
	end

	-- What a program that ended in the middle has left is taken back, but for what somebody has changed since.
	local function make_whole(steps, fail, next_)
		--: is(steps, results.OperationSequence); is(fail, Function({ results.ErrorResult }, {})); is(next_, Function({}, {}))
		--: returns()
		if is_whole or not unfinished then return next_() end
		local own = unfinished
		steps.set_current_operation(own.read(function(text)
			if text.discriminator ~= "done" then return fail(text) end
			local writes = text.value ~= "" and read_writes(text.value) or nil
			if not writes then
				is_whole = true
				return next_()
			end
			local after = {}
			--: is(after, List(keepings.Wrote))
			for i, one in ipairs(writes) do after[i] = keepings.create_write_result(one.after and (one.new_key or one.key or "") or "") end
			local left, at = reversed(writes, after), 0
			local function go_on()
				--: returns()
				at = at + 1
				local one = left[at]
				if one then
					-- It fails for all that wasn't changed yet, or is another by now.
					steps.set_current_operation(keeping.write(one, function(result)
						if result.discriminator == "not now" or result.discriminator == "stopped" or result.discriminator == "unclear" then return fail(result) end
						go_on()
					end))
				else
					steps.set_current_operation(own.write("", function(cleared)
						if cleared.discriminator ~= "done" then return fail(cleared) end
						is_whole = true
						next_()
					end))
				end
			end
			go_on()
		end))
	end

	-- All that is there now.
	-- next_(what it is now, or nil: it's gone since it was listed)
	local function look_at(steps, one, fail, next_)
		--: is(steps, results.OperationSequence); is(one, keepings.Listed); is(fail, Function({ results.ErrorResult }, {})); is(next_, Function({ Optional(Seen) }, {}))
		--: returns()
		local key, known = one.key, seen[one.key]
		steps.set_current_operation(one.read(function(content)
			if content.discriminator == "failed" then return next_(nil) end
			if content.discriminator ~= "done" then return fail(content) end
			local head = known and known.head
			if not head or head.content ~= content.value then
				local read = notation.read(key, content.value)
				head = nil
				if read then
					local own = { key = key, content = content.value, read = read } --: is(own, Head)
					head = own
				end
			end
			next_({ version = one.version, head = head })
		end))
	end

	-- What there is, with this one as it is now: a note, a file that isn't one, or neither.
	local function put_instead(key, head, is_file)
		--: is(key, String); is(head, Optional(Head)); is(is_file, Boolean)
		--: returns()
		local index = current
		if not index then return end
		local was = index.by_key[key]
		if was and head then
			if was == head then return end
			local new = keepings.instead(notation, index, was, head)
			if new then
				current = new
				return
			end
		elseif not was and not head and is_file == (index.files[key] == true) then return end
		local heads, files = {}, {}
		--: is(heads, List(Head)); is(files, List(String))
		for _, one in ipairs(index.heads) do if one.key ~= key then heads[#heads + 1] = one end end
		if head then heads[#heads + 1] = head end
		table.sort(heads, function(a, b) return a.key < b.key end)
		for one in pairs(index.files) do if one ~= key then files[#files + 1] = one end end
		if is_file then files[#files + 1] = key end
		table.sort(files)
		current = keepings.index(notation, heads, files)
	end

	local function load(steps, fail, next_)
		--: is(steps, results.OperationSequence); is(fail, Function({ results.ErrorResult }, {})); is(next_, Function({ Index }, {}))
		--: returns()
		local known_index, before, find_one = current, count_heard, keeping.find_one
		local key, heard_at = next(to_look_at)
		if known_index and not key then return steps.set_current_operation(later(function() next_(known_index) end, results.success_without_value)) end
		if known_index and key and find_one then
			local again = load
			local function lose(trouble)
				--: is(trouble, results.ErrorResult)
				--: returns()
				heard_something(nil)
				fail(trouble)
			end
			local function over(head, is_file)
				--: is(head, Optional(Head)); is(is_file, Boolean)
				--: returns()
				-- Else somebody else has done it, or it's another again.
				if to_look_at[key] == heard_at then
					to_look_at[key] = nil
					put_instead(key, head, is_file)
				end
				again(steps, fail, next_)
			end
			return steps.set_current_operation(find_one(key, function(found)
				if found.discriminator ~= "done" then return lose(found) end
				local one, known = found.value, seen[key]
				readers[key], names_of_files[key] = one and one.read or nil, one and one.name or nil
				if not one then
					seen[key] = nil
					return over(nil, false)
				end
				if not one.is_note then return over(nil, true) end
				if known and known.version == one.version and one.version ~= "" then return over(known.head, known.head == nil) end
				look_at(steps, one, lose, function(own)
					seen[key] = own
					over(own and own.head, own ~= nil and own.head == nil)
				end)
			end))
		end
		make_whole(steps, fail, function()
			steps.set_current_operation(keeping.list(function(listed)
				if listed.discriminator ~= "done" then return fail(listed) end
				local all, at, files, heads, now = listed.value, 0, {}, {}, {}
				--: is(files, List(String)); is(heads, List(Head)); is(now, Map(String, Seen))
				readers, names_of_files = {}, {}
				table.sort(all, function(a, b) return a.key < b.key end)
				local function take(key, own)
					--: is(key, String); is(own, Seen)
					--: returns()
					now[key] = own
					local head = own.head
					if head then heads[#heads + 1] = head else files[#files + 1] = key end
				end
				local function go_on()
					--: returns()
					while true do
						at = at + 1
						local one = all[at]
						if not one then break end
						local key, known = one.key, seen[one.key]
						readers[key], names_of_files[key] = one.read, one.name
						if not one.is_note then files[#files + 1] = key
						elseif known and known.version == one.version and one.version ~= "" then take(key, known)
						else
							if steps.is_canceled() then return fail({ discriminator = "stopped" }) end
							return look_at(steps, one, fail, function(own)
								if own then take(key, own) end
								go_on()
							end)
						end
					end
					seen = now
					local index = keepings.index(notation, heads, files)
					if count_following > 0 and before == count_heard then current, to_look_at = index, {} end
					next_(index)
				end
				go_on()
			end))
		end)
	end

	local make_page

	local function make_note(head)
		--: is(head, Head)
		--: returns(Note)
		local who, read = who_of(head.key), head.read
		-- As it is now, wherever that is.
		local function find(steps, told, next_)
			--: is(steps, results.OperationSequence); is(told, Function({ results.ErrorResult }, {})); is(next_, Function({ Index, Head }, {}))
			--: returns()
			load(steps, told, function(index)
				local now = index.by_key[keys[who] or ""]
				if not now then return told(results.failed(GONE)) end
				next_(index, now)
			end)
		end
		local own = { key = head.key, title = read.title, properties = read.properties, day = read.day, read = function(told)
			local steps = results.create_operation_sequence()
			find(steps, told, function(index, now) told(results.success(make_page(index, now))) end)
			return steps.operation
		end, list_links_here = function(told)
			--: is(told, results.ResultCallback(List(notebooks.Reference)))
			local steps = results.create_operation_sequence()
			find(steps, told, function(index, now)
				local all = {}
				--: is(all, List(notebooks.Reference))
				local page, last = nil, nil
				--: is(page, Optional(Page)); is(last, Optional(Head))
				for _, one in ipairs(keepings.leading_to(notation, index, now.key)) do
					local own = one.head == last and page or make_page(index, one.head)
					page, last = own, one.head
					local there = own.links[one.number]
					if there then all[#all + 1] = { page = own, link = there } end
				end
				told(results.success(all))
			end)
			return steps.operation
		end } --: is(own, Note)
		notes_told[own] = { who = who, key = head.key, content = head.content }
		return own
	end

	local function make_file(key)
		--: is(key, String)
		--: returns(notebooks.AttachedFile)
		local own = { name = names_of_files[key] or key:match("[^/]*$") or key, is_same_as = function(other) return files_told[other] == key end, read = function(told)
			local steps = results.create_operation_sequence()
			load(steps, told, function()
				local read = readers[key]
				if not read then return told(results.failed(GONE)) end
				steps.set_current_operation(read(told))
			end)
			return steps.operation
		end } --: is(own, notebooks.AttachedFile)
		files_told[own] = key
		return own
	end

	-- Writes these, and then looks again: next_(Index, keys). undo is what takes it back.
	local function perform(steps, writes, fail, next_)
		--: is(steps, results.OperationSequence); is(writes, List(Write)); is(fail, Function({ results.ErrorResult }, {})); is(next_, Function({ Index, List(keepings.Wrote) }, {}))
		--: returns()
		write_all(steps, writes, fail, function(done)
			for i, one in ipairs(writes) do
				local key, now = one.key, done[i]
				if one.before and key and now and now.key ~= "" then moved(key, now.key) end
			end
			-- It's there, whatever becomes of looking at it.
			load(steps, function(trouble) fail({ discriminator = "unclear", error_message = "it was written, but then an error occurred: " .. results.error_message_from_result(trouble) }) end, function(index) next_(index, done) end)
		end)
	end

	-- The same, where notes that got their key only by that are linked: with that key, as a second change. `done` is then what came of both.
	local function perform_named(steps, writes, items, of, fail, next_)
		--: is(steps, results.OperationSequence); is(writes, List(Write)); is(items, List(Item)); is(of, Map(Item, Number)); is(fail, Function({ results.ErrorResult }, {})); is(next_, Function({ Index, List(keepings.Wrote) }, {}))
		--: returns()
		perform(steps, writes, fail, function(index, done)
			local real, more, whose = {}, {}, {}
			--: is(real, Map(String, String)); is(more, List(Write)); is(whose, List(Number))
			for _, item in ipairs(items) do
				local own = done[of[item] or 0]
				if own and is_nameless(item.key) then real[item.key or ""] = own.key end
			end
			for i, one in ipairs(writes) do
				local own, after = done[i], one.after
				if own and after and after:find(NAMELESS, 1, true) then
					local now = own.content or after
					local named = now:gsub("f00dfeedc0de4a11bead%x%x%x%x%x%x%x%x%x%x%x%x", real)
					if named ~= now then more[#more + 1], whose[#whose + 1] = { key = own.key, before = now, after = named, new_key = nil }, i end
				end
			end
			if #more == 0 then return next_(index, done) end
			perform(steps, more, function(trouble)
				write_all(steps, reversed(writes, done), function(other) fail({ discriminator = "unclear", error_message = "the notes were saved, but not the links between them: " .. results.error_message_from_result(trouble) .. "; " .. results.error_message_from_result(other) }) end, function() fail(trouble) end)
			end, function(last, wrote)
				for i, number in ipairs(whose) do
					local own, change = wrote[i], more[i]
					if own and change then done[number] = { key = own.key, content = own.content or change.after } end
				end
				next_(last, done)
			end)
		end)
	end

	local function undoing(writes, done)
		--: is(writes, List(Write)); is(done, List(keepings.Wrote))
		--: returns(Function({ results.ResultCallback(Nothing) }, { Running }))
		return function(told)
			--: is(told, results.ResultCallback(Nothing))
			local steps, back = results.create_operation_sequence(), reversed(writes, done)
			load(steps, told, function(index)
				for _, one in ipairs(back) do
					local now = index.by_key[one.key or ""]
					if (now and now.content or nil) ~= one.before then return told(results.failed((one.key or "a note") .. ": " .. CHANGED)) end
				end
				perform(steps, back, told, function() told(results.success_without_value) end)
			end)
			return steps.operation
		end
	end

	local function do_task(key_then, content_then, task, doing, told)
		--: is(key_then, String); is(content_then, String); is(task, keepings.RawTask); is(doing, keepings.Doing); is(told, results.ResultCallback(tasks.Task))
		--: returns(Running)
		local steps, who, line = results.create_operation_sequence(), who_of(key_then), content_then:sub(task.from_source + 1, task.to_source)
		load(steps, told, function(index)
			local head = index.by_key[keys[who] or ""]
			if not head then return told(results.failed(GONE)) end
			local found, number, times = nil, 0, 0
			--: is(found, Optional(keepings.RawTask))
			-- Something else in the note can have changed.
			for i, one in ipairs(head.read.tasks) do
				if head.content:sub(one.from_source + 1, one.to_source) == line then
					times = times + 1
					if times == 1 or head.content == content_then and one.from_source == task.from_source then found, number = one, i end
				end
			end
			if not found or times > 1 and head.content ~= content_then then return told(results.failed(CHANGED)) end
			local content, why = notation.do_task(head.content, found, doing)
			local again = content and notation.read(head.key, content)
			if not content or not again then return told(results.failed(why or "it can't be done here")) end
			if doing.discriminator == "remove" and #again.tasks >= #head.read.tasks or doing.discriminator ~= "remove" and #again.tasks ~= #head.read.tasks then return told(results.failed("it would have a different meaning here")) end
			perform(steps, { { key = head.key, before = head.content, after = content } }, told, function(now)
				local there = now.by_key[head.key]
				local page = there and make_page(now, there)
				local own = page and page.tasks[math.min(number, #page.tasks)]
				local gone = { key = "", title = task.title, notes = "", labels = task.labels, is_done = task.is_done, is_recurring = false, subtasks = {} } --: is(gone, tasks.Task)
				if doing.discriminator == "remove" then told(results.success(gone))
				elseif own then told(results.success(own.task))
				else told({ discriminator = "unclear", error_message = CHANGED }) end
			end)
		end)
		return steps.operation
	end

	-- key: which of the note's
	local function make_task(head, raw, key)
		--: is(head, Head); is(raw, keepings.RawTask); is(key, String)
		--: returns(tasks.Task)
		local function doing(what)
			--: is(what, keepings.Doing)
			--: returns(Function({ results.ResultCallback(tasks.Task) }, { Running }))
			return function(told) return do_task(head.key, head.content, raw, what, told) end
		end
		return { key = key .. " " .. head.key, title = raw.title, notes = "", due = raw.due, priority = raw.priority, labels = raw.labels, is_done = raw.is_done, done_at_unix_seconds = raw.done_at_unix_seconds, is_recurring = raw.comes_back, subtasks = {},
			finish = raw.can_finish and doing({ discriminator = "finish" }) or nil, reopen = doing({ discriminator = "reopen" }), change = function(changes, told) return doing({ discriminator = "change", changes = changes })(told) end, remove = function(told)
				--: is(told, results.ResultCallback(Nothing))
				return doing({ discriminator = "remove" })(function(result) if result.discriminator == "done" then told(results.success_without_value) else told(result) end end)
			end }
	end

	make_page = function(index, head)
		--: is(index, Index); is(head, Head)
		--: returns(Page)
		local note, read, links, all = make_note(head), head.read, {}, {}
		--: is(links, List(notebooks.Link)); is(all, List(notebooks.TaskThere))
		for i, link in ipairs(read.links) do
			local meaning = notation.meaning(index, head.key, link.address)
			local to = nil
			--: is(to, Optional(notebooks.Target))
			if meaning.discriminator == "note" then
				local who, part = who_of(meaning.key), meaning.part
				to = { discriminator = "note", part = part, open = function(told)
					--: is(told, results.ResultCallback(notebooks.Spot))
					local steps = results.create_operation_sequence()
					load(steps, told, function(now)
						local there = now.by_key[keys[who] or ""]
						if not there then return told(results.failed(GONE)) end
						local page = make_page(now, there)
						local block = part and notation.find_part(there.read, part) or nil
						local spot = { page = page, block = block, is_part_lost = part ~= nil and block == nil } --: is(spot, notebooks.Spot)
						told(results.success(spot))
					end)
					return steps.operation
				end }
			elseif meaning.discriminator == "file" then to = { discriminator = "file", file = make_file(meaning.key) }
			elseif meaning.discriminator == "address" then to = { discriminator = "address", address = meaning.address }
			elseif meaning.discriminator == "nothing yet" then to = { discriminator = "nothing yet", title = meaning.title }
			else to = { discriminator = "unknown", why = meaning.why } end
			links[i] = { block = link.block, from_byte = link.from_byte, to_byte = link.to_byte, property_name = link.property_name, is_embedded = link.is_embedded, to = to }
		end
		-- By the line that says it, so that it's another one once that changes.
		local distinct = distinct_keys.create_deduplicator()
		for i, raw in ipairs(read.tasks) do all[i] = { block = raw.block, task = make_task(head, raw, (distinct(distinct_keys.key_from_content({ raw.block and head.content:sub(raw.from_source + 1, raw.to_source) or "" })):gsub(" ", "-"))) } end
		local own = { note = note, document = read.document, links = links, sayings = read.sayings, tasks = all, board = read.board } --: is(own, Page)
		return own
	end

	-- foreseen: nil: it's done, and told says so. Otherwise it's only told what would be.
	local function change_or_foresee(edits, told, foreseen)
		--: is(edits, List(notebooks.Edit)); is(told, results.ResultCallback(notebooks.Changed)); is(foreseen, Optional(results.ResultCallback(notebooks.Foreseen)))
		--: returns(Running)
		local steps = results.create_operation_sequence()
		load(steps, told, function(before)
			local items, by_key, losses, made = {}, {}, {}, {}
			--: is(made, Map(List(documents.DocumentBlock), Item))
			-- As index_now makes it, as long as no note has another name.
			local current = nil
			--: is(current, Optional(Index))
			--: is(items, List(Item)); is(by_key, Map(String, Item)); is(losses, List(results.DataLoss))
			local function lose(what, why, content) losses[#losses + 1] = { lost_item_description = what, identifying_content = content, reason = why } end
			--: is(lose, nested_markup.DataLossCallback)
			local function item_of(head)
				--: is(head, Head)
				--: returns(Item)
				local known = by_key[head.key]
				if known then return known end
				local own = { was = head, key = head.key, content = head.content, read = head.read, is_gone = false, is_goal = false, renamed = {} } --: is(own, Item)
				current = nil
				items[#items + 1], by_key[head.key] = own, own
				return own
			end
			-- The one that this was told of, if it's still so.
			local function find(known, is_as_told)
				--: is(known, Optional(Told)); is(is_as_told, Boolean)
				--: returns(Optional(Item), Optional(String))
				if not known then return nil, "this isn't a note of this notebook" end
				local head = before.by_key[keys[known.who] or ""]
				if not head then return nil, GONE end
				if head.content ~= known.content then return nil, CHANGED end
				local own = item_of(head)
				if own.is_gone then return nil, "it's removed by another of these edits" end
				if is_as_told and own.content ~= known.content then return nil, "an earlier one of these edits changes the same note" end
				own.is_goal = true
				return own, nil
			end
			local function put(item, placed, why)
				--: is(item, Item); is(placed, Optional(keepings.Placed)); is(why, Optional(String))
				--: returns(Optional(String))
				if not placed then return why or "it can't be done here" end
				local read, trouble = notation.read(placed.key or item.key or "", placed.content)
				if not read then return trouble or "the result couldn't be read" end
				if current and table.concat(notation.names_of(item.key or "", item.read), "\0") ~= table.concat(notation.names_of(placed.key or item.key or "", read), "\0") then current = nil end
				item.key, item.content, item.read = placed.key or item.key, placed.content, read
				return nil
			end
			local function head_of(item)
				--: is(item, Item)
				--: returns(Head)
				return { key = item.key or "", content = item.content, read = item.read }
			end
			local function index_now()
				--: returns(Index)
				if current then return current end
				local heads, files = {}, {}
				--: is(heads, List(Head)); is(files, List(String))
				for _, head in ipairs(before.heads) do if not by_key[head.key] then heads[#heads + 1] = head end end
				for _, item in ipairs(items) do if not item.is_gone then heads[#heads + 1] = head_of(item) end end
				for key in pairs(before.files) do files[#files + 1] = key end
				table.sort(files)
				local own = keepings.index(notation, heads, files)
				current = own
				return own
			end

			-- blocks: as they were told, edit.block among them.
			local function put_link(item, blocks, edit)
				--: is(item, Item); is(blocks, List(documents.DocumentBlock)); is(edit, notebooks.NewNoteLink)
				--: returns(Optional(String))
				local read = item.read
				-- The block that the page was told with, in the content as it is.
				local number, block = nil, nil
				--: is(number, Optional(Number)); is(block, Optional(documents.TextBlock))
				for i, one in ipairs(documents.list_text_blocks(blocks)) do if one == edit.block then number = i end end
				if number then block = text_there(read, number, edit.block.text, edit.to_byte) end
				local place = block and read.reading.text_places[block]
				if not block or not place then return "an earlier one of these edits changes the same text" end
				local problem = documents.find_range_error(block, edit.from_byte, edit.to_byte)
				if problem then return problem end
				local meaning, to = nil, edit.to
				--: is(meaning, Optional(keepings.Meaning))
				local named = ""
				if to.discriminator == "note" or to.discriminator == "new note" then
					local goal, trouble, goal_blocks, goal_content = nil, nil, {}, nil
					--: is(goal, Optional(Item)); is(trouble, Optional(String)); is(goal_blocks, List(documents.DocumentBlock)); is(goal_content, Optional(String))
					if to.discriminator == "note" then
						goal, trouble = find(notes_told[to.page.note], false)
						goal_blocks, goal_content = to.page.document.blocks, to.page.document.content
						if goal and goal ~= item then goal.is_goal = false end
					else goal, trouble, goal_blocks = made[to.note.blocks], "the note isn't in the same edits", to.note.blocks end
					if not goal then return trouble or GONE end
					local wanted, part = to.block, nil
					--: is(part, Optional(String))
					if wanted then
						-- The one that was told may have been read another time.
						local other, at, wanted_text = nil, 0, documents.text_block_from_block(wanted)
						--: is(other, Optional(documents.DocumentBlock))
						if goal.content == goal_content then other = twin(goal_blocks, goal.read.document.blocks, wanted) end
						for i, one in ipairs(documents.list_text_blocks(goal_blocks)) do if one == wanted_text then at = i end end
						if wanted_text then other = text_there(goal.read, at, wanted_text.text, #wanted_text.text) or other end
						if not other then return "an earlier one of these edits changes the same note" end
						local content, name, no = nil, nil, nil
						--: is(content, Optional(String)); is(name, Optional(String)); is(no, Optional(String))
						name, content, no = notation.name_part(goal.content, goal.read, other)
						if not name then return no or "links can't point there" end
						part = name
						if content and content ~= goal.content then
							local bad = put(goal, { key = goal.key, content = content }, nil)
							if bad then return bad end
							if goal == item then
								-- Its places are others now.
								read, block = goal.read, text_there(goal.read, number or 0, edit.block.text, edit.to_byte)
								place = block and read.reading.text_places[block]
								if not block or not place then return "the link can't point there" end
							end
						end
					end
					meaning, named = { discriminator = "note", key = goal.key or "", part = part }, goal.read.title
				elseif to.discriminator == "file" then
					local key = files_told[to.file]
					if not key then return "this isn't a file of this notebook" end
					meaning, named = { discriminator = "file", key = key }, to.file.name
				elseif to.discriminator == "address" then meaning, named = { discriminator = "address", address = to.address }, to.address
				else meaning, named = { discriminator = "nothing yet", title = to.title }, to.title end
				local is_there = edit.from_byte < edit.to_byte
				local text = is_there and block.text:sub(edit.from_byte + 1, edit.to_byte) or named
				local index, key = index_now(), item.key or ""
				local link, no = notation.link(index, key, meaning, text, edit.is_embedded)
				if not link then return no or "such a link can't be written here" end
				local from, till = nil, nil
				--: is(from, Optional(Number)); is(till, Optional(Number))
				if is_there then
					local pieces = source.list_source_segments(place, edit.from_byte, edit.to_byte)
					local first, last = pieces[1], pieces[#pieces]
					if first and last then from, till = first.source_start_byte, last.source_end_byte end
				else
					from = source.find_source_position(place, edit.from_byte) or place.insertion_byte
					till = from
				end
				if not from or not till then return "nothing can be inserted there" end
				-- There "|" ends the cell.
				if place.syntax_context == "cell" then link = link:gsub("\\?|", "\\|") end
				local count_before, text_before = #read.links, block.text
				local bad = put(item, { key = item.key, content = item.content:sub(1, from) .. link .. item.content:sub(till + 1) }, nil)
				if bad then return bad end
				if #item.read.links ~= count_before + 1 then return "it wouldn't be read as a link there" end
				for _, one in ipairs(item.read.links) do
					if one.from_source == from then
						if not same_meaning(notation.meaning(index, key, one.address), meaning) then return "it would point somewhere else" end
						local own = one.block
						if is_there and not edit.is_embedded and own and own.text ~= text_before then return "it would change the text there" end
						return nil
					end
				end
				return "it wouldn't be read as a link there"
			end
			local function new_link(edit)
				--: is(edit, notebooks.NewLink)
				--: returns(Optional(String))
				local item, why = find(notes_told[edit.page.note], false)
				if not item then return why end
				local own = { block = edit.block, from_byte = edit.from_byte, to_byte = edit.to_byte, is_embedded = edit.is_embedded, to = edit.to } --: is(own, notebooks.NewNoteLink)
				return put_link(item, edit.page.document.blocks, own)
			end
			-- Once all of the new notes are there. The last one in a text comes first, so that the places of the others are as they were told.
			local function put_links_of(note, item)
				--: is(note, notebooks.NewNote); is(item, Item)
				--: returns()
				local links = {}
				--: is(links, List(notebooks.NewNoteLink))
				for i, one in ipairs(note.links or {}) do links[i] = one end
				table.sort(links, function(a, b) return a.from_byte > b.from_byte end)
				for _, one in ipairs(links) do
					local to = one.to
					local goal = to.discriminator == "new note" and made[to.note.blocks] or nil
					local kept_of = {}
					--: is(kept_of, List({ item = Item, content = String, read = keepings.Read }))
					kept_of[1] = { item = item, content = item.content, read = item.read }
					if goal and goal ~= item then kept_of[2] = { item = goal, content = goal.content, read = goal.read } end
					local why, text = put_link(item, note.blocks, one), one.block.text:sub(one.from_byte + 1, one.to_byte)
					local function back() for _, own in ipairs(kept_of) do own.item.content, own.item.read = own.content, own.read end end
					local to_note, is_to_part = goal and to.discriminator == "new note" and to.note or nil, to.discriminator == "new note" and to.block ~= nil
					if why and to_note and is_to_part then
						-- To the note, then, if not to that part of it.
						back()
						lose("the part that a link points to", why, text)
						why = put_link(item, note.blocks, { block = one.block, from_byte = one.from_byte, to_byte = one.to_byte, is_embedded = one.is_embedded, to = { discriminator = "new note", note = to_note, block = nil } })
					end
					if why then
						back()
						lose("a link", why, text)
					end
				end
			end

			local function apply(edit, next_)
				--: is(edit, notebooks.Edit); is(next_, Function({ Optional(String) }, {}))
				--: returns()
				if edit.discriminator == "new note" then
					local board = edit.board
					if board and (board.format ~= notation.board_format or #edit.blocks > 0 or edit.day) then return next_("there is no such board here") end
					local text = notation.write_blocks(edit.blocks, lose)
					local placed, why = notation.add(index_now(), { title = edit.title, day = edit.day, text = text, properties = edit.properties, board = board and board.content })
					local read = placed and notation.read(placed.key or "", placed.content)
					if not placed or not read then return next_(why or "it can't be written here") end
					-- Until it has one that it's found by, links have this instead.
					local key = placed.key or NAMELESS .. ("%012x"):format(#items + 1)
					local own = { was = nil, key = key, content = placed.content, read = read, is_gone = false, is_goal = true, renamed = {} } --: is(own, Item)
					items[#items + 1], made[edit.blocks] = own, own
					if not current then index_now() else keepings.put_in(notation, current, head_of(own)) end
					return next_(nil)
				elseif edit.discriminator == "new content" then
					local known = notes_told[edit.page.note]
					local head = known and before.by_key[keys[known.who] or ""]
					if edit.should_merge and known and head and head.content ~= known.content and not by_key[head.key] then
						local both, conflicts = joining.merge_texts(known.content, edit.document.content, head.content)
						local first = conflicts[1]
						if not both then return next_("the same text was also changed elsewhere: " .. (first and (first.theirs ~= "" and first.theirs or first.original) or "")) end
						local own = item_of(head)
						own.is_goal = true
						return next_(put(own, { key = own.key, content = both }, nil))
					end
					local item, why = find(known, true)
					if not item then return next_(why) end
					return next_(put(item, { key = item.key, content = edit.document.content }, nil))
				elseif edit.discriminator == "new board" then
					local item, why = find(notes_told[edit.page.note], true)
					if not item then return next_(why) end
					local there = item.read.board
					if not there or there.format ~= edit.board.format then return next_("this note isn't such a board") end
					return next_(put(item, { key = item.key, content = edit.board.content }, nil))
				elseif edit.discriminator == "new title" then
					local item, why = find(notes_told[edit.note], false)
					if not item then return next_(why) end
					return next_(put(item, notation.retitle(index_now(), head_of(item), edit.title)))
				elseif edit.discriminator == "new properties" then
					local item, why = find(notes_told[edit.note], false)
					if not item then return next_(why) end
					return next_(put(item, notation.set(index_now(), head_of(item), edit.taken, edit.put)))
				elseif edit.discriminator == "removal" then
					local item, why = find(notes_told[edit.note], false)
					if item then item.is_gone, current = true, nil end
					return next_(why)
				elseif edit.discriminator == "new link" then return next_(new_link(edit))
				elseif edit.discriminator == "new sayings" then
					local item, why = find(notes_told[edit.page.note], true)
					if not item then return next_(why) end
					local block = twin(edit.page.document.blocks, item.read.document.blocks, edit.block)
					if not block then return next_("this block isn't on this page") end
					local content, no = notation.say(item.content, item.read, block, edit.taken, edit.put)
					return next_(put(item, content and { key = item.key, content = content }, no))
				else
					local item, why = find(notes_told[edit.page.note], true)
					local do_change = edit.page.document.create_changed_document
					if not item or not do_change then return next_(why or "it can't be changed") end
					local block = edit.block
					if block.discriminator ~= "heading" then return next_("this isn't a heading") end
					local number = 0
					for i, one in ipairs(documents.list_text_blocks(edit.page.document.blocks)) do if one == block then number = i end end
					local all = { { discriminator = "replace text", block = block, start_byte = 0, end_byte = #block.text, replacement_text = edit.text } }
					--: is(all, List(documents.DocumentChange))
					steps.set_current_operation(do_change(all, function(result)
						if result.discriminator ~= "done" then return next_(results.error_message_from_result(result)) end
						for _, loss in ipairs(result.value.data_losses) do lose(loss.lost_item_description, loss.reason, loss.identifying_content) end
						local bad = put(item, { key = item.key, content = result.value.value.content }, nil)
						if bad then return next_(bad) end
						local now = documents.list_text_blocks(item.read.document.blocks)[number]
						local part = now and notation.name_part(item.content, item.read, now)
						if part then item.renamed[number] = part end
						next_(nil)
					end))
				end
			end

			-- What a link has to mean now that meant this before; nil if it's all the same.
			local function still(meant)
				--: is(meant, keepings.Meaning)
				--: returns(Optional(keepings.Meaning))
				if meant.discriminator == "file" then return meant end
				if meant.discriminator ~= "note" then return nil end
				local goal, part = by_key[meant.key], meant.part
				if not goal then return meant end
				local key, was = goal.key, goal.was
				if goal.is_gone or not key then return nil end
				local block, now = part and was and notation.find_part(was.read, part), nil
				--: is(now, Optional(String))
				if block and was then for i, one in ipairs(documents.list_text_blocks(was.read.document.blocks)) do if one == documents.text_block_from_block(block) then now = goal.renamed[i] end end end
				return { discriminator = "note", key = key, part = now or part }
			end

			-- Links that would lead somewhere else than before lead there again.
			local function mend()
				--: returns(Optional(String))
				local is_same = true
				for _, item in ipairs(items) do
					local was = item.was
					if not was then is_same = false
					elseif not item.is_gone then
						if was.key ~= item.key or next(item.renamed) ~= nil or table.concat(notation.names_of(was.key, was.read), "\0") ~= table.concat(notation.names_of(item.key or "", item.read), "\0") then is_same = false end
					end
				end
				if is_same then return nil end
				local now = index_now()
				for _, head in ipairs(before.heads) do
					local item = by_key[head.key]
					if not item or not item.is_gone then
						local key, read, content, changes, had = item and item.key or head.key, item and item.read or head.read, item and item.content or head.content, {}, {}
						--: is(changes, List(source.SourceEdit)); is(had, Set(String))
						local wanted = {}
						--: is(wanted, Map(Number, keepings.Meaning))
						for _, link in ipairs(head.read.links) do had[link.address] = true end
						for i, link in ipairs(read.links) do
							local meant = had[link.address] and still(notation.meaning(before, head.key, link.address)) or nil
							if meant then
								if not same_meaning(notation.meaning(now, key, link.address), meant) then
									local link_text, why = notation.relink(now, key, content:sub(link.from_source + 1, link.to_source), meant)
									if not link_text then return (why or "a link can't be changed") .. ", in " .. read.title end
									changes[#changes + 1] = { part_index = 1, source_start_byte = link.from_source, source_end_byte = link.to_source, text = link_text }
									wanted[i] = meant
								end
							end
						end
						if #changes > 0 then
							local own = item or item_of(head)
							local count_links = #read.links
							local bad = put(own, { key = own.key, content = edited(content, changes) }, nil)
							if bad then return bad end
							if #own.read.links ~= count_links then return "a link couldn't be changed in " .. read.title end
							for i, meant in pairs(wanted) do
								local link = own.read.links[i]
								if not link or not same_meaning(notation.meaning(now, key, link.address), meant) then return "a link would point somewhere else, in " .. read.title end
							end
						end
					end
				end
				return nil
			end

			local function finish()
				--: returns()
				for _, edit in ipairs(edits) do
					if edit.discriminator ~= "new note" then continue end
					local item = made[edit.blocks]
					if item then put_links_of(edit, item) end
				end
				local why = mend()
				if why then return told(results.failed(why)) end
				local writes, of, count_others = {}, {}, 0
				--: is(writes, List(Write)); is(of, Map(Item, Number))
				for _, item in ipairs(items) do
					local was, own = item.was, nil
					--: is(own, Optional(Write))
					if not was then own = { key = not is_nameless(item.key) and item.key or nil, before = nil, after = item.content, new_key = nil }
					elseif item.is_gone then own = { key = was.key, before = was.content, after = nil, new_key = nil }
					elseif item.content ~= was.content or item.key ~= was.key then
						own = { key = was.key, before = was.content, after = item.content, new_key = nil }
						if item.key ~= was.key then own.new_key = item.key end
						if not item.is_goal then count_others = count_others + 1 end
					end
					if own then
						writes[#writes + 1] = own
						of[item] = #writes
					end
				end
				if foreseen then
					local index = index_now()
					local own = { pages = {}, count_others = count_others, losses = losses } --: is(own, notebooks.Foreseen)
					for _, edit in ipairs(edits) do
						if edit.discriminator ~= "new note" then continue end
						local item = made[edit.blocks]
						if item then own.pages[#own.pages + 1] = make_page(index, head_of(item)) end
					end
					return foreseen(results.success(own))
				end
				perform_named(steps, writes, items, of, told, function(index, done)
					local all = {}
					--: is(all, List(Note))
					for _, item in ipairs(items) do
						if item.is_goal and not item.is_gone then
							local now = done[of[item] or 0]
							local head = index.by_key[now and now.key or item.key or ""]
							if head then all[#all + 1] = make_note(head) end
						end
					end
					local changed = { notes = all, count_others = count_others, losses = losses, undo = undoing(writes, done) } --: is(changed, notebooks.Changed)
					told(results.success(changed))
				end)
			end
			local at = 0
			local function go_on(why)
				--: is(why, Optional(String))
				--: returns()
				if why then return told(results.failed(why)) end
				at = at + 1
				local edit = edits[at]
				if edit then apply(edit, go_on) else finish() end
			end
			go_on(nil)
		end)
		return steps.operation
	end
	local function change(edits, told)
		--: is(edits, List(notebooks.Edit)); is(told, results.ResultCallback(notebooks.Changed))
		--: returns(Running)
		return change_or_foresee(edits, told, nil)
	end
	local function foresee(edits, told)
		--: is(edits, List(notebooks.Edit)); is(told, results.ResultCallback(notebooks.Foreseen))
		--: returns(Running)
		return change_or_foresee(edits, function(result) if result.discriminator ~= "done" then told(result) else return end end, told)
	end

	-- One note that is there, or a new one: make(Index) says what it's to be.
	local function place(make, told)
		--: is(make, Function({ Index }, { Optional(keepings.Placed), Optional(String) })); is(told, results.ResultCallback(Note))
		--: returns(Running)
		local steps, times = results.create_operation_sequence(), 0
		local function try()
			--: returns()
			times = times + 1
			load(steps, told, function(index)
				local placed, why = make(index)
				if not placed then return told(results.failed(why or "it can't be written here")) end
				local there = index.by_key[placed.key or ""]
				local write = { key = placed.key, before = there and there.content, after = placed.content, new_key = nil } --: is(write, Write)
				if there and there.content == placed.content then return told(results.success(make_note(there))) end
				perform(steps, { write }, function(trouble)
					-- Somebody else has just written there.
					if trouble.discriminator == "failed" and times < TIMES then return try() end
					told(trouble)
				end, function(now, done)
					local first = done[1]
					local head = now.by_key[first and first.key or ""]
					if head then told(results.success(make_note(head))) else told({ discriminator = "unclear", error_message = "it was written, but no longer exists" }) end
				end)
			end)
		end
		try()
		return steps.operation
	end

	local function text_of(head)
		--: is(head, Head)
		--: returns(property.Property)
		return { discriminator = "text", name = "text", text = documents.plain_text_from_blocks(head.read.document.blocks) }
	end
	local own = { name = options.name, change = change, foresee = foresee, find_items = function(wanted, told)
		--: is(wanted, List(property.Condition)); is(told, results.ResultCallback(results.ListPage(Note)))
		local steps = results.create_operation_sequence()
		load(steps, told, function(index)
			local all = {}
			--: is(all, List(Note))
			for _, head in ipairs(index.heads) do
				local note = make_note(head)
				local known = notebooks.properties_of(note)
				known[#known + 1] = text_of(head)
				if property.matches_conditions(known, wanted) then all[#all + 1] = note end
			end
			told(results.success_with_list_page(all, nil))
		end)
		return steps.operation
	end, find_one = function(key, told)
		local steps = results.create_operation_sequence()
		load(steps, told, function(index)
			local head = index.by_key[key]
			told(results.success(head and make_note(head)))
		end)
		return steps.operation
	end, write_down = function(text, told)
		return place(function(index) return notation.jot(index, text) end, told)
	end } --: is(own, notebooks.Notebook)

	if notation.has_days then
		own.note_of_day = function(day, told)
			--: is(day, days.Day); is(told, results.ResultCallback(Note))
			--: returns(Running)
			if not days.is_valid_day(day) then return later(told, results.failed("there is no such day")) end
			return place(function(index)
				local head = index.of_day[keepings.day_text(day)]
				if head then return { key = head.key, content = head.content }, nil end
				return notation.add(index, { title = nil, day = day, text = "", properties = {} })
			end, told)
		end
	end

	local add_file = keeping.add_file
	if add_file then
		own.add_file = function(file, told)
			--: is(told, results.ResultCallback(notebooks.AttachedFile))
			return add_file(file, function(added) if added.discriminator == "done" then told(results.success(make_file(added.value))) else told(added) end end)
		end
	end

	local follow = keeping.follow
	if follow then
		own.subscribe_to_changes = function(follower)
			--: is(follower, results.EventListener(notebooks.Happening))
			--: returns(Running)
			local is_over, is_looking, is_again, known, following = false, false, false, nil, nil
			--: is(known, Optional(Map(String, Head))); is(following, Optional(Running))
			local steady = results.create_order_enforcing_listener(follower)
			-- What was heard of since it was looked at last; is_any: it can be more than that.
			local heard, is_any = {}, true
			--: is(heard, Map(String, Boolean)); is(is_any, Boolean)
			local function look()
				--: returns()
				if is_over then return end
				if is_looking then
					is_again = true
					return
				end
				is_looking, is_again = true, false
				local function ended()
					is_looking = false
					if is_again then look() end
				end
				local wanted, is_all = heard, is_any
				heard, is_any = {}, false
				load(results.create_operation_sequence(), function(trouble)
					if is_over then return end
					is_any = true
					steady.on_interrupted(results.error_message_from_result(trouble))
					ended()
				end, function(index)
					if is_over then return end
					local last = known
					if last and not is_all then
						steady.on_started({ can_have_missed_events = false })
						for key in pairs(wanted) do
							local old, head = last[key], index.by_key[key]
							last[key] = head
							if old and not head then steady.on_event({ discriminator = "removed", note = make_note(old) })
							elseif head and not old then steady.on_event({ discriminator = "added", note = make_note(head) })
							elseif old and head and old.content ~= head.content then steady.on_event({ discriminator = "changed", note = make_note(head) }) end
							if is_over then return end
						end
						return ended()
					end
					local now = {}
					--: is(now, Map(String, Head))
					for _, head in ipairs(index.heads) do now[head.key] = head end
					known = now
					steady.on_started({ can_have_missed_events = false })
					if last then
						for key, head in pairs(last) do if not now[key] then steady.on_event({ discriminator = "removed", note = make_note(head) }) end end
						for _, head in ipairs(index.heads) do
							local old = last[head.key]
							if not old then steady.on_event({ discriminator = "added", note = make_note(head) })
							elseif old.content ~= head.content then steady.on_event({ discriminator = "changed", note = make_note(head) }) end
							if is_over then return end
						end
					end
					ended()
				end)
			end
			count_following = count_following + 1
			following = follow(function(key)
				heard_something(key)
				if key then heard[key] = true else is_any = true end
				look()
			end, function(trouble)
				-- Nobody hears anything from here on, so nothing is known without looking.
				heard_something(nil)
				count_following = count_following - 1
				if is_over then return end
				steady.on_interrupted(results.error_message_from_result(trouble))
			end)
			look()
			return { cancel = function()
				if is_over then return end
				is_over = true
				heard_something(nil)
				count_following = count_following - 1
				if following then following.cancel() end
			end }
		end
	end

	local heads_of, subscribe_to_changes = weak_map(), own.subscribe_to_changes
	--: is(heads_of, Map(Note, Head))
	local follow_all, is_hearing = nil, nil
	--: is(follow_all, Optional(sources.SubscribeToChanges)); is(is_hearing, Optional(Function({}, { Boolean })))
	if subscribe_to_changes then follow_all, is_hearing = sources.create_change_subscription(subscribe_to_changes, function(happening) return happening.note.key end) end
	local function whole(head)
		--: is(head, Head)
		--: returns(changes.ChangedItem(Note))
		local note, known = make_note(head), seen[head.key]
		heads_of[note] = head
		return { key = head.key, stamp = known and known.version or "", item = note }
	end
	notebooks.sources[own] = { list_changes = function(known, told)
		local steps = results.create_operation_sequence()
		load(steps, told, function(index)
			local listed = {}
			--: is(listed, List(changes.StampedKey))
			for i, head in ipairs(index.heads) do
				local last = seen[head.key]
				listed[i] = { key = head.key, stamp = last and last.version or "" }
			end
			steps.set_current_operation(changes.compare_stamps(known, listed, told, function(same, others)
				local new = changes.create_empty_change_set(true) --: is(new, changes.ChangeSet(Note))
				new.unchanged_keys = same
				for _, one in ipairs(others) do
					local head = index.by_key[one.key]
					if head then new.changed_items[#new.changed_items + 1] = whole(head) end
				end
				told(results.success(new))
			end))
		end)
		return steps.operation
	end, find_items_by_keys = function(wanted, told)
		local steps = results.create_operation_sequence()
		load(steps, told, function(index)
			local found = { items_by_key = {}, error_messages_by_key = {} } --: is(found, sources.FetchedItems(Note))
			for _, key in ipairs(wanted) do
				local head = index.by_key[key]
				if head then found.items_by_key[key] = whole(head) end
			end
			told(results.success(found))
		end)
		return steps.operation
	end, request_item_properties = function(_, note, _, next_)
		local known, head = notebooks.properties_of(note), heads_of[note]
		if head then known[#known + 1] = text_of(head) end
		return next_(known, nil)
	end, subscribe_to_item_changes = follow_all, is_notified_immediately = function() return is_hearing ~= nil and is_hearing() and not keeping.is_heard_late end, check_interval_ms = sources.DEFAULT_CHECK_INTERVAL_MS, has_hierarchical_keys = false, version = "1" }
	return own
end
