-- Keeps the edited texts of each thing, including unsaved changes and undo steps, so that they're restored when the thing is opened again, even after its window was closed. The things' own files are only changed by "Save".
--
--   written.new({ journal, saved, now_unix_seconds, now_ms, wake, changed, trouble }) -> Written_
--     saved: an earlier out(), or nil. changed(): out() has changed. trouble(why): writing failed
--     In all functions, key is the location of the thing. Things that weren't opened for DAYS are forgotten, unless they have unsaved changes
--     texts(key) -> its texts, by field, with their undo steps
--     heard(key, name, how, edit, field): an edit, as reported by ui.persistent_state. It's written when the next step begins, or after LATEST_MS
--     adopt(key, name, saved): adds a text from elsewhere
--     unsaved() -> the keys of the things whose texts aren't saved, as far as is known here: one in a window can have been saved since. is_unsaved(key): whether it's one of them
--     before(key) -> the view's state from when the window was closed, as JSON, or nil
--     count_kept_view_states(key) -> how many closed windows' view states are kept: several if they had different unsaved changes
--     closed(key, how, is_unsaved, is_wanted): the window was closed. how: the view's state. is_wanted: keep that state even if there are no texts
--     left(key, how, is_unsaved, is_wanted): the same for a window whose changes no other window of the thing had. Unsaved ones that another such window has left stay, and before() gives them after these
--     took(key): a window has what before() gave, and keeps it itself from now on
--     stands(key, how, is_unsaved): a view that no window keeps the state of is like this now. before() gives it, also if the program ends without closing the view; so before closed or left, took has to be called
--     settle(): writes pending edits
--     rewrite_texts_typed_since_start(): writes each of them in full into a new file, for when writing to the journal has failed
--     moved(after): after(key) -> the thing's new location, or nil if it hasn't moved
--     forget(is_gone): is_gone(key): the thing there was permanently deleted, so its texts and undo steps are, too
--     out() -> JSON
local edits = require("text.edit")
local fields = require("ui.text_field")
local journals = require("pdog.journal")
local json = require("web.json")
local pieces = require("text.piece_tree")
local values = require("web.json_validation")

local M = {}

--: local Json = json.Json
--: extends(edits.SavedTextState, fields.SavedFieldState)
-- more: the states of other windows that were closed with unsaved changes, the last one last.
--: Entry = { texts = Map(String, Number), how = Optional(Json), more = List(Json), is_unsaved = Boolean, seen = Number }
-- A long text that is still being written. steps: the edits since. whole(): all of it was added. failed(why): writing it failed.
--: Begun = { number = Number, go_on = journals.GoOn, steps = List(journals.Step), whole = Function({}, {}), failed = Function({ String }, {}) }
-- A file that isn't on the disk as a whole yet. before: the number of the one that it replaces, which applies until then.
--: Fresh = { before = Optional(Number) }
-- A text that was edited since the program started. is_text_of_closed_window: its window is closed, and it's only kept in case it has to be written again. waiting: the part of its last step that isn't written yet. since: when that began.
--: Live = { key = String, name = String, number = Optional(Number), waiting = Optional(OneOf(journals.New, journals.More)), since = Number, last_edited_text_field = Optional(fields.Field), is_text_of_closed_window = Boolean }
--: Options = { journal = journals.Journal, saved = Optional(Json), now_unix_seconds = Function({}, { Number }), now_ms = Function({}, { Number }), wake = Function({ Function({}, {}), Optional(Number) }, {}), changed = Function({}, {}), trouble = Function({ String }, {}) }
--: is_data_type(Options)
local Written_ = {} --: is_interface(Written_)
function Written_.stands(thing_location, view_state, has_unsaved_changes)
	--: is(thing_location, String); is(view_state, Json); is(has_unsaved_changes, Boolean)
	--: returns()
end
function Written_.took(thing_location)
	--: is(thing_location, String)
	--: returns()
end
function Written_.left(thing_location, view_state, has_unsaved_changes, is_view_state_wanted)
	--: is(thing_location, String); is(view_state, Json); is(has_unsaved_changes, Boolean); is(is_view_state_wanted, Boolean)
	--: returns()
end
function Written_.forget(is_permanently_deleted)
	--: is(is_permanently_deleted, Function({ String }, { Boolean }))
	--: returns()
end
function Written_.unsaved()
	--: returns(List(String))
end
function Written_.is_unsaved(thing_location)
	--: is(thing_location, String)
	--: returns(Boolean)
end
function Written_.texts(thing_location)
	--: is(thing_location, String)
	--: returns(Map(String, fields.SavedFieldState))
end
function Written_.heard(thing_location, field_name, edit_history_change_kind, text_edit, text_field)
	--: is(thing_location, String); is(field_name, String); is(edit_history_change_kind, String); is(text_edit, edits.Edit); is(text_field, fields.Field)
	--: returns()
end
function Written_.adopt(thing_location, field_name, saved_field_state)
	--: is(thing_location, String); is(field_name, String); is(saved_field_state, fields.SavedFieldState)
	--: returns()
end
function Written_.before(thing_location)
	--: is(thing_location, String)
	--: returns(Optional(Json))
end
function Written_.count_kept_view_states(thing_location)
	--: is(thing_location, String)
	--: returns(Number)
end
function Written_.closed(thing_location, view_state, has_unsaved_changes, is_view_state_wanted)
	--: is(thing_location, String); is(view_state, Json); is(has_unsaved_changes, Boolean); is(is_view_state_wanted, Boolean)
	--: returns()
end
function Written_.settle()
	--: returns()
end
function Written_.moved(find_location_after_move)
	--: is(find_location_after_move, Function({ String }, { Optional(String) }))
	--: returns()
end
function Written_.rewrite_texts_typed_since_start()
	--: returns()
end
function Written_.out()
	--: returns(Json)
end

local DAYS = 60
-- The most that can be lost if the program or computer crashes (ms).
local LATEST_MS = 1000
-- For how long a long text is written without a pause.
local AT_ONCE_MS = 8
-- How long it waits if the disk is slower.
local BEHIND_MS = 20

local function object(fields_)
	--: is(fields_, Map(String, Json))
	--: returns(Json)
	return { discriminator = "object", fields = fields_ }
end

function M.new(o)
	--: is(o, Options)
	--: returns(Written_)
	local journal, all, live, begun, is_failing = o.journal, {}, {}, {}, false
	local fresh = {} --: is(fresh, Map(Number, Fresh))
	--: is(all, Map(String, Entry)); is(live, Map(String, Live)); is(begun, List(Begun)); is(is_failing, Boolean)
	local function entry_of(key)
		--: is(key, String)
		--: returns(Entry)
		local one = all[key] or { texts = {}, how = nil, more = {}, is_unsaved = false, seen = o.now_unix_seconds() }
		--: is(one, Entry)
		all[key] = one
		return one
	end

	pcall(function()
		for key, one in pairs(values.expect_fields(o.saved)) do
			pcall(function()
				local f, texts = values.expect_fields(one), {} --: is(texts, Map(String, Number))
				for name, number in pairs(values.expect_fields(f.texts)) do texts[name] = values.expect_number(number) end
				local more = {} --: is(more, List(Json))
				for i, state in ipairs(type(f.more) == "table" and values.expect_items(f.more) or {}) do more[i] = state end
				all[key] = { texts = texts, how = f.how, more = more, is_unsaved = values.expect_boolean(f.is_unsaved), seen = values.expect_number(f.seen) }
			end)
		end
	end)
	local known = {} --: is(known, Set(Number))
	for _, one in pairs(all) do for _, number in pairs(one.texts) do known[number] = true end end
	for _, one in ipairs(journal:others(known)) do
		local entry = entry_of(one.of)
		local before = entry.texts[one.name]
		-- The later one started with everything from the earlier one.
		if before and before > one.number then journal:forget(one.number)
		else
			if before then journal:forget(before) end
			entry.texts[one.name], entry.is_unsaved = one.number, true
		end
	end
	for key, one in pairs(all) do
		if not one.is_unsaved and one.seen < o.now_unix_seconds() - DAYS * 86400 then
			for _, number in pairs(one.texts) do journal:forget(number) end
			all[key] = nil
		end
	end

	local function check(ok, why)
		--: is(ok, Boolean); is(why, Optional(String))
		--: returns()
		if ok then return end
		if not is_failing then o.trouble(why or "") end
		is_failing = true
	end
	local function begun_as(number)
		--: is(number, Optional(Number))
		--: returns(Optional(Begun), Number)
		for i, one in ipairs(begun) do if one.number == number then return one, i end end
		return nil, 0
	end
	-- The next part of a long one.
	local function go_on(now)
		--: is(now, Begun)
		--: returns()
		local ok, why, is_all = now.go_on()
		check(ok, why)
		if ok and not is_all then return end
		local _, i = begun_as(now.number)
		table.remove(begun, i)
		if not ok then return now.failed(why or "") end
		now.whole()
		for _, step in ipairs(now.steps) do check(journal:add(now.number, step)) end
	end
	local function finish(number)
		--: is(number, Optional(Number))
		--: returns()
		local now = begun_as(number)
		while now do
			go_on(now)
			now = begun_as(number)
		end
	end
	local function begin_more()
		local now = begun[1]
		if not now then return end
		local until_ms = o.now_ms() + AT_ONCE_MS
		while begun[1] == now and not journal:is_behind() and o.now_ms() < until_ms do go_on(now) end
		if #begun > 0 then o.wake(begin_more, o.now_ms() + (journal:is_behind() and BEHIND_MS or 1)) end
	end
	local function begin(one, state)
		--: is(one, Live); is(state, edits.SavedTextState)
		--: returns()
		local entry = entry_of(one.key)
		finish(entry.texts[one.name])
		local mine, wrong = nil, nil --: is(mine, Optional(Number)); is(wrong, Optional(String))
		-- The next edit starts another file. What this one replaces still applies, or else what is in it.
		local function failed(why)
			--: is(why, String)
			--: returns()
			wrong = why
			check(false, why)
			local number = mine
			if not number then return end
			if one.number == number then one.number, one.waiting = nil, nil end
			local _, i = begun_as(number)
			if i > 0 then table.remove(begun, i) end
			local own = fresh[number]
			local before = own and own.before
			if not own or not before then return end
			fresh[number] = nil
			if entry.texts[one.name] == number then entry.texts[one.name] = before end
			for _, other in pairs(fresh) do if other.before == number then other.before = before end end
			journal:forget(number)
			o.changed()
		end
		local number, why, rest = journal:begin(one.key, one.name, state, failed)
		if not number then return check(false, why) end
		mine = number
		local before = entry.texts[one.name]
		one.number, entry.texts[one.name], entry.is_unsaved = number, number, true
		fresh[number] = { before = before }
		if wrong then return failed(wrong) end
		local function whole()
			journal:settled(number, function(ok)
				local own = fresh[number]
				if not ok or not own then return end
				fresh[number], is_failing = nil, false
				if own.before then journal:forget(own.before) end
				o.changed()
			end)
		end
		if not rest then return whole() end
		begun[#begun + 1] = { number = number, go_on = rest, steps = {}, whole = whole, failed = failed }
		if #begun == 1 then o.wake(begin_more, o.now_ms() + 1) end
	end
	local function write(one, step)
		--: is(one, Live); is(step, journals.Step)
		--: returns()
		local number = one.number
		local now = begun_as(number)
		if now then
			now.steps[#now.steps + 1] = step
		elseif number then check(journal:add(number, step)) end
	end
	local function settle_one(one)
		--: is(one, Live)
		--: returns()
		local waiting = one.waiting
		one.waiting = nil
		if waiting then write(one, waiting) end
	end
	local function wait(one, step)
		--: is(one, Live); is(step, OneOf(journals.New, journals.More))
		--: returns()
		one.since, one.waiting = o.now_ms(), step
	end
	local is_waiting = false
	local function look()
		--: returns()
		is_waiting = false
		local least = nil --: is(least, Optional(Number))
		for _, one in pairs(live) do
			if one.waiting then
				if o.now_ms() >= one.since + LATEST_MS then settle_one(one) else least = math.min(least or math.huge, one.since + LATEST_MS) end
			end
		end
		if least then
			is_waiting = true
			o.wake(look, least)
		end
	end

	local function closed(key, how, is_unsaved, is_wanted)
		--: is(key, String); is(how, Json); is(is_unsaved, Boolean); is(is_wanted, Boolean)
		--: returns()
		for name, one in pairs(live) do if one.key == key then
			settle_one(one)
			one.is_text_of_closed_window = true
			-- It's needed until its file has all of it.
			local number = one.number
			if number then journal:settled(number, function(is_journal_file_written) if is_journal_file_written and not begun_as(number) and live[name] == one then live[name] = nil end end) end
		end end
		if not is_wanted and not all[key] then return end
		local entry = entry_of(key)
		entry.how, entry.is_unsaved, entry.seen = how, is_unsaved, o.now_unix_seconds()
		o.changed()
	end
	local out = {
		texts = function(key)
			local found, entry = {}, all[key] --: is(found, Map(String, fields.SavedFieldState))
			if entry then
				entry.seen = o.now_unix_seconds()
				for name, number in pairs(entry.texts) do
					finish(number)
					local one = journal:text(number)
					if one then found[name] = one.saved end
				end
			end
			return found
		end,
		adopt = function(key, name, saved)
			local one = { key = key, name = name, number = nil, waiting = nil, since = 0, last_edited_text_field = nil, is_text_of_closed_window = false } --: is(one, Live)
			live[key .. "\n" .. name] = one
			begin(one, { content = saved.content, anchor = saved.anchor, caret = saved.caret, affinity = saved.affinity, undo_stack = saved.undo_stack, redo_stack = saved.redo_stack })
		end,
		heard = function(key, name, how, edit, field)
			local place = key .. "\n" .. name
			local one = live[place]
			-- After its window was closed, a text is written into a new file.
			if not one or one.is_text_of_closed_window then
				local new = { key = key, name = name, number = nil, waiting = nil, since = 0, last_edited_text_field = nil, is_text_of_closed_window = false } --: is(new, Live)
				live[place] = new
				one = live[place]
			end
			one.last_edited_text_field = field
			if how == "anew" then
				one.waiting = nil
				local state = field.edited_text:create_saved_state()
				if one.number and state then begin(one, state) end
				return
			end
			if not one.number then
				local state = field.edited_text:create_saved_state()
				-- A password is never written to disk.
				if not state then return end
				if how == "new" then
					-- Save the state from before this step.
					table.remove(state.undo_stack)
					state.content = edits.undo_edit_in_content(state.content, edit)
					local before = edit.selections_before[#edit.selections_before]
					if before then state.anchor, state.caret = before.anchor, before.caret end
					wait(one, { discriminator = "new", edit = edit })
				end
				begin(one, state)
			elseif how == "new" then
				settle_one(one)
				wait(one, { discriminator = "new", edit = edit })
			elseif how == "more" then
				-- Both contain the complete step.
				local waiting = one.waiting
				if not waiting then wait(one, { discriminator = "more", edit = edit })
				elseif waiting.discriminator == "new" then one.waiting = { discriminator = "new", edit = edit }
				else one.waiting = { discriminator = "more", edit = edit } end
			else
				settle_one(one)
				if how == "undo" then write(one, { discriminator = "undo" }) else write(one, { discriminator = "redo" }) end
			end
			if one.waiting and not is_waiting then
				is_waiting = true
				o.wake(look, one.since + LATEST_MS)
			end
		end,
		before = function(key) return all[key] and all[key].how end,
		count_kept_view_states = function(key)
			local entry = all[key]
			return entry and (entry.how ~= nil and 1 or 0) + #entry.more or 0
		end,
		unsaved = function()
			local out = {} --: is(out, List(String))
			for key, one in pairs(all) do if one.is_unsaved then out[#out + 1] = key end end
			return out
		end,
		is_unsaved = function(key) return all[key] ~= nil and all[key].is_unsaved end,
		closed = closed,
		left = function(key, how, is_unsaved, is_wanted)
			local entry = all[key]
			local before = entry and entry.is_unsaved and entry.how
			if entry and before then
				if not is_unsaved then return end
				entry.more[#entry.more + 1] = before
			end
			closed(key, how, is_unsaved, is_wanted)
		end,
		took = function(key)
			local entry = all[key]
			if not entry then return end
			entry.how = table.remove(entry.more)
			if not entry.how and next(entry.texts) == nil then entry.is_unsaved = false end
			o.changed()
		end,
		stands = function(key, how, is_unsaved)
			if not is_unsaved and not all[key] then return end
			local entry = entry_of(key)
			entry.how, entry.is_unsaved, entry.seen = how, is_unsaved, o.now_unix_seconds()
		end,
		settle = function()
			for _, one in pairs(live) do settle_one(one) end
			while begun[1] do go_on(begun[1]) end
		end,
		rewrite_texts_typed_since_start = function()
			for _, one in pairs(live) do
				local entry, last_edited_text_field = all[one.key], one.last_edited_text_field
				local saved_text_state = entry and last_edited_text_field and last_edited_text_field.edited_text:create_saved_state()
				if entry and saved_text_state then
					-- The saved text state includes the step that waits.
					one.waiting = nil
					local had_unsaved_changes = entry.is_unsaved
					begin(one, saved_text_state)
					entry.is_unsaved = had_unsaved_changes
				end
			end
			while begun[1] do go_on(begun[1]) end
		end,
		forget = function(is_gone)
			--: is(is_gone, Function({ String }, { Boolean }))
			for name, one in pairs(live) do if is_gone(one.key) then live[name] = nil end end
			for key, entry in pairs(all) do if is_gone(key) then
				for _, number in pairs(entry.texts) do
					finish(number)
					-- The one that it replaces is still there until this one is on the disk.
					local before = fresh[number] and fresh[number].before
					if before then journal:forget(before) end
					fresh[number] = nil
					journal:forget(number)
				end
				all[key] = nil
			end end
			o.changed()
		end,
		moved = function(after)
			local new = {} --: is(new, Map(String, Entry))
			for key, one in pairs(all) do new[after(key) or key] = one end
			all = new
			local moved = {} --: is(moved, Map(String, Live))
			for _, one in pairs(live) do
				one.key = after(one.key) or one.key
				moved[one.key .. "\n" .. one.name] = one
			end
			live = moved
			o.changed()
		end,
		out = function()
			local by_key = {} --: is(by_key, Map(String, Json))
			for key, one in pairs(all) do
				local texts = {} --: is(texts, Map(String, Json))
				for name, number in pairs(one.texts) do
					local own = fresh[number]
					if own then texts[name] = own.before else texts[name] = number end
				end
				by_key[key] = object({ texts = object(texts), how = one.how, more = #one.more > 0 and { discriminator = "list", items = one.more } or nil, is_unsaved = one.is_unsaved, seen = one.seen })
			end
			return object(by_key)
		end,
	} --: is(out, Written_)
	return out
end

return M
