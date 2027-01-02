-- What was typed and isn't saved, written down as it goes (pdog.edited_texts, pdog.journal).
local fields = require("ui.text_field")
local journals = require("pdog.journal")
local pieces = require("text.piece_tree")
local writtens = require("pdog.edited_texts")
local support = ...
local eq = support.eq
local T = {}

local function disk()
	local files = {}
	return files, { read = function(name) return files[name] end, replace = function(name, bytes, done)
		files[name] = bytes
		done(true)
	end, begin = function(name)
		files[name] = ""
		return { append = function(text) files[name] = files[name] .. text end, call_when_written = function(done) done(true) end, close = function() end }
	end, remove = function(name) files[name] = nil end, part = function(name, from, count) return files[name] and files[name]:sub(from + 1, from + count) end, list = function()
		local out = {}
		for name in pairs(files) do out[#out + 1] = name end
		return out
	end }
end
-- wakes: what waits for its time, which only comes when somebody says so.
local function started(on_disk, saved)
	local wakes = {}
	return writtens.new({ journal = journals.new(on_disk, error), saved = saved, now_unix_seconds = function() return 0 end, now_ms = function() return 0 end, wake = function(f, at) wakes[f] = at end, changed = function() end, trouble = error }), wakes
end
local function typed_in(written, text)
	local field = fields.new({ text = text, is_multiline = true, now_ms = function() return 0 end })
	field.edited_text.on_edit_history_changed = function(how, edit) written.heard("thing", "text", how, edit, field) end
	field.edited_text:select(0, 0)
	return field
end
local function count(files)
	local n = 0
	for _ in pairs(files) do n = n + 1 end
	return n
end

local LONG = ('"Größe"\t\\ 世界\n'):rep(30000)

function T.a_long_text_is_written_in_parts()
	local files, on_disk = disk()
	local written = started(on_disk, nil)
	local field = typed_in(written, LONG)
	field.edited_text:type_text("a") field.edited_text:type_text("b")
	field.edited_text:undo()
	field.edited_text:paste("c")
	assert(#files["written.1"] < #LONG / 2, "only its beginning so far")
	written.settle()
	local again = started(on_disk, written.out()).texts("thing").text
	eq(pieces.get_text(again.content) == "c" .. LONG, true)
	eq(#again.undo_stack, 1)
end

function T.a_crash_leaves_the_one_before()
	local files, on_disk = disk()
	local written = started(on_disk, nil)
	typed_in(written, LONG).edited_text:type_text("first")
	written.settle()
	written.closed("thing", { discriminator = "null" }, true, true)
	-- Another one begins, and the program ends in the middle of it.
	typed_in(written, "second" .. LONG).edited_text:type_text("x")
	eq(count(files), 2)
	local after = started(on_disk, written.out())
	eq(count(files), 1)
	eq(pieces.get_text(after.texts("thing").text.content) == "first" .. LONG, true)
end

function T.places_far_from_each_other_are_changed_apart()
	local lines = {}
	for i = 1, 3000 do lines[i] = "line " .. i .. "\n" end
	local before = table.concat(lines)
	lines[2], lines[2900] = "other\n", "another one\n"
	local after = table.concat(lines)
	local field = fields.new({ text = before, is_multiline = true, now_ms = function() return 0 end })
	local at = before:find("line 1500", 1, true) - 1
	field.edited_text:select(at, at)
	field:update_text(after)
	eq(field:get_text() == after, true)
	eq(#field.edited_text.undo_stack[1].replacements, 2)
	eq(after:sub(field.edited_text.caret + 1, field.edited_text.caret + 9), "line 1500")
	field:undo_or_redo(false)
	eq(field:get_text() == before, true)
end

function T.texts_are_written_in_full_again_after_writing_failed()
	local files, on_disk = disk()
	local is_unwritable = false
	local begin_journal_file = on_disk.begin
	on_disk.begin = function(name, failed)
		if not is_unwritable then return begin_journal_file(name, failed) end
		return { append = function() end, call_when_written = function(done) done(false) end, close = function() end }
	end
	local reported_failure_count = 0
	local written = writtens.new({ journal = journals.new(on_disk, error), now_unix_seconds = function() return 0 end, now_ms = function() return 0 end, wake = function() end, changed = function() end, trouble = function() reported_failure_count = reported_failure_count + 1 end })
	is_unwritable = true
	typed_in(written, "kept").edited_text:type_text("typed ")
	-- As at quit, where the windows are closed before everything is written again.
	written.closed("thing", { discriminator = "null" }, true, true)
	eq(count(files), 0)
	is_unwritable = false
	written.rewrite_texts_typed_since_start()
	local again = started(on_disk, written.out()).texts("thing").text
	eq(pieces.get_text(again.content), "typed kept")
end

-- A field with the text "thing" that was read after a start, whose edits are written down.
local function create_text_field_on_text_read_after_restart(restarted)
	local field = fields.new({ is_multiline = true, now_ms = function() return 0 end }, restarted.texts("thing").text)
	field.edited_text.on_edit_history_changed = function(how, edit) restarted.heard("thing", "text", how, edit, field) end
	return field
end

-- A long text that only undo needs is in the file and not in memory, wherever the file goes on to.
function T.what_undo_needs_is_read_from_the_file()
	local files, on_disk = disk()
	local written = started(on_disk, nil)
	local field = typed_in(written, "ab" .. LONG .. "yz")
	field.edited_text:select(1, 2 + #LONG)
	field.edited_text:paste("-")
	field.edited_text:type_text("é")
	local held = field.edited_text.undo_stack[1].replacements[1].removed_source
	local in_memory = held.read_text_range
	written.settle()
	assert(held.read_text_range ~= in_memory)
	eq(held.byte_count, #LONG + 1)
	eq(field:get_text(), "a-éyz")
	field.edited_text:undo() field.edited_text:undo()
	eq(field:get_text() == "ab" .. LONG .. "yz", true)
	field.edited_text:redo() field.edited_text:redo()
	written.settle()
	-- The program ends in the middle of the next long one.
	field.edited_text:select_all()
	field.edited_text:paste(LONG)
	written.settle()
	local whole = files["written.1"]
	for _, left in ipairs({ 1, 2, #LONG }) do
		files["written.1"] = whole:sub(1, -left)
		local again = started(on_disk, written.out()).texts("thing").text
		eq(pieces.get_text(again.content) == (left == 1 and LONG or "a-éyz"), true)
	end
	files["written.1"] = whole
	-- After each start it's begun anew with the next edit, and the file before is gone.
	local out = written.out()
	for round = 1, 3 do
		local next_one = started(on_disk, out)
		local on = create_text_field_on_text_read_after_restart(next_one)
		on.edited_text:type_text("" .. round)
		next_one.settle()
		out = next_one.out()
		eq(count(files), 1)
		while #on.edited_text.undo_stack > 0 do on.edited_text:undo() end
		eq(on:get_text() == "ab" .. LONG .. "yz", true)
		while #on.edited_text.redo_stack > 0 do on.edited_text:redo() end
		eq(on:get_text() == LONG .. ("123"):sub(1, round), true)
		next_one.settle()
	end
	-- Only the last 500 steps are kept.
	local last = started(on_disk, out)
	local on = create_text_field_on_text_read_after_restart(last)
	for i = 1, 501 do on.edited_text:paste("x") end
	last.settle()
	local after = started(on_disk, last.out()).texts("thing").text
	eq(#after.undo_stack, 500)
	eq(pieces.get_text(after.content) == LONG .. "123" .. ("x"):rep(501), true)
	-- Without the file nothing can be undone past it, and nothing breaks.
	field.edited_text.on_edit_history_changed = nil
	local stuck = {}
	field.edited_text.on_history_step_failed = function(is_forth) stuck[#stuck + 1] = is_forth end
	eq(field:undo_or_redo(false), true)
	eq(files["written.1"], nil)
	while field.edited_text.undo_stack[1] do
		local before = #field.edited_text.undo_stack
		field.edited_text:undo()
		if #field.edited_text.undo_stack == before then break end
	end
	eq(#field.edited_text.undo_stack, 1)
	eq(field:get_text(), "a-yz")
	eq(#stuck, 1) eq(stuck[1], false)
	eq(field:undo_or_redo(false), false)
end

return T
