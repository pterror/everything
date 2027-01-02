-- The text of a file while it's open, whichever Way shows it: what is typed is in the file once the person says so, and never over what somebody else has written there meanwhile. Until then it's kept with
-- all that can be undone (pdog.edited_texts).
-- A file has one text, however many windows show it, and in whichever Ways: with one history of what was typed, one encoding, and one state of being saved (File). Each window has its own selection, folding and comparison
-- (View_). The exceptions are texts with an encoding of others, and those that are derived from something.
--
--   open_text.open(around, coloring, join, told, encoding): told(text), or told(nil) if it isn't a text, or is too long. coloring: which languages (writing.languages) can be highlighted, and what does that;
--     since: what the lines are compared with that are marked as changed (Since); nil: none are
--     language: the person's, by which an encoding is guessed. encoding: an pdog.transcoded_text_file that others use, too; nil: one of its own
--     join(base, mine, theirs) -> what both did to base; or nil if it isn't to be done without a person, and what to say then
--   text.field: what is typed (ui.text_field); saved: what the Way's out() had besides, by name
--     page(sheet, more) -> the page with `more` above and the text itself, in a fixed-width font if it's code
--     top(sheet) -> what is to be said and asked above it, as things of a page. is_troubled(): whether there is any of it
--     bytes(), file_bytes(): what the file would have if this were saved, and what it has. now(file, mine): these two, as bytes, are what the file has and what is here now, such as after another view changed them.
--       Both are in UTF-8, whatever is in the file. recoded(): the encoding is another one now
--       is_settled(): nothing is being written, and nobody else has changed the file
--     tools: as those of a View. The text begins read-only, and the only tool lets the person change it; nil if the file can't be written
--     out(own) -> own with what this has to have again. closing(), unsaved(), close(told), actions(), history, looked(), reload(told): as those of a View
local changes = require("object_store.change_tracking")
local colorers = require("writing.syntax_highlighter")
local earlier = require("files.previous_versions")
local elements = require("ui.elements")
local encoded = require("pdog.transcoded_text_file")
local fields = require("ui.text_field")
local invoking = require("actions.action")
local places = require("actions.new_item_location")
local json = require("web.json")
local languages = require("writing.languages")
local looks = require("ui.style_sheets")
local results = require("results")
local pieces = require("text.piece_tree")
local long = require("text.virtualized_layout")
local outlines = require("writing.outlines")
local text_files = require("pdog.text_files")
local things = require("ui.page_description")
local typing = require("ui.text_field_renderer")
local way = require("pdog.viewer")

local M = {}

-- As fields.version gives it. Only ui.text_field knows what is in it: in a page it's another one.
--: local Version = pieces.PieceTree
--: Join = Function({ String, String, String }, { Optional(String), Optional(String) })
-- outliner: another one, with writing.outlines' languages, which outlined() gives.
-- of(at): of the file at this address, as files.previous_versions has it. later(f): runs f soon.
local Since = {} --: is_interface(Since)
function Since.of(file_address, on_previous_content)
	--: is(file_address, String); is(on_previous_content, earlier.PreviousContentCallback)
	--: returns(Optional(Function({}, {})))
end
function Since.later(deferred_function)
	--: is(deferred_function, Function({}, {}))
	--: returns()
end
--: Coloring = { since = Optional(Since), outliner = Optional(colorers.SyntaxHighlighter), outlined = Optional(Function({}, { List(languages.Language) })), languages = List(languages.Language), colorer = colorers.SyntaxHighlighter, language = Optional(String) }
--: is_data_type(Coloring)
-- is_shared: other windows of the file show the same text, with the same changes.
--: Text = { is_shared = Boolean, tools = Optional(List(way.Tool)), field = fields.Field, page = Function({ looks.StyleSheet, List(things.PageElement) }, { things.Page }), saved = Map(String, json.Json), top = Function({ looks.StyleSheet }, { List(things.PageElement) }), is_troubled = Function({}, { Boolean }), out = Function({ Map(String, json.Json) }, { json.Json }), bytes = Function({}, { String }), tell_unsaved_text_content = Function({}, { Optional(way.Given) }), file_bytes = Function({}, { String }), now = Function({ String, String }, {}), is_settled = Function({}, { Boolean }), recoded = Function({}, {}), unsaved = Function({}, { Boolean }), closing = Function({}, {}), close = Function({ Function({}, {}) }, {}), actions = Function({}, { List(invoking.Action) }), history = way.History, looked = Function({}, {}), reload = Function({ Function({ Optional(String) }, {}) }, {}) }

-- show: what differs from the file is another now. mark: the text of the last commit reads otherwise. closed: nothing is written any more.
--: View_ = { around = way.ViewerContext, field = fields.Field, show = Function({}, {}), mark = Function({}, {}), is_changed = Function({}, { Boolean }), recoded = Function({}, {}), look_again = Function({ Optional(String), Boolean, Optional(Boolean) }, {}) }
-- given: what is in the file, as far as is known here. coming: what is being written into it. theirs: what somebody else has put there while something was typed here. Until the person says which of the two stays, nothing is
-- written. All three as versions, which share the text with what is typed as far as possible: comparing them is cheap, and a long text is in memory only once.
-- trouble: why what was to be saved isn't in the file. is_unwritable: it's about a character that this encoding doesn't have. version: which version of the file `given` is.
-- starts_over: it reads otherwise now, so nothing that was done to it can be undone. is_recoded: the earlier version may read otherwise, too. is_again: it's to be read once it's written.
-- hearers: of the next reading. closers: hear once nothing more is going to be written.
--: File = { at = String, waiting = List(Function({}, {})), views = List(View_), state = Optional(State) }
--: State = { given = Version, form = text_files.Form, coming = Optional(Version), theirs = Optional(Version), trouble = Optional(String), is_again = Boolean, is_unwritable = Boolean, starts_over = Boolean, version = Optional(String), hearers = List(Function({ Optional(String) }, {})), closers = List(Function({}, {})), is_recoded = Boolean, encoding = encoded.Encoded, noted = changes.ChangeLog, applying = Optional(way.Applying) }

-- It's in memory once, with an index of about 13 %, and a second and third time only for a moment, such as while it's read, saved or compared. It isn't mapped: if another program
-- shortened the file, reading the missing part would end this program, and if it changed the file, what is typed would belong to another text.
-- The files that are open. view: the first of the windows; while a file is still read, there are none, and `waiting` go on once it's known whether it's a text.
local open_files = {} --: is(open_files, List(File))

local MOST_BYTES = 100 * 2 ^ 20
-- Languages for prose, which keep the usual font. TAB: in spaces.
local PROSE = { asciidoc = true, markdown = true, typst = true } --: is(PROSE, Map(String, Boolean))
local TAB = 4

local open
-- As `open`, once it's known that it's a text. is_first: no other window shows it.
-- What a step of a text is called, by the kind of its edit (text.edit): kinds of typing are single words, other kinds are descriptions.
local function step_text(kind)
	--: is(kind, String)
	--: returns(String)
	return kind:find(" ", 1, true) and kind or kind == "pasting" and "paste" or "typing"
end
M.step_text = step_text

local function show(around, coloring, join, told, file, s, is_first, own, begins)
	--: is(around, way.ViewerContext); is(coloring, Coloring); is(join, Optional(Join)); is(told, Function({ Optional(Text) }, {}))
	--: is(file, File); is(s, State); is(is_first, Boolean); is(own, Map(String, json.Json)); is(begins, String)
	--: returns()
	local kept, noted = around.kept, s.noted
	-- is_said: that it's saved is still to be read.
	local is_said = false --: is(is_said, Boolean)
	local field = nil --: is(field, Optional(fields.Field))
	-- The window goes on with another file, which has all of this text.
	local is_taken = false
	local function typed()
		--: returns(Version)
		return field and field:get_content() or s.given
	end
	-- since_commit: with that instead of the file.
	local is_comparing, since_commit = false, false --: is(is_comparing, Boolean); is(since_commit, Boolean)
	-- What the file had in the last commit, and followed_at: at which address that is followed; "": not.
	local since, committed, commit_bytes, followed_at, unfollow, is_closed = coloring.since, nil, nil, "", nil, false
	--: is(since, Optional(Since)); is(committed, Optional(Version)); is(commit_bytes, Optional(String)); is(unfollow, Optional(Function({}, {}))); is(is_closed, Boolean)
	-- The text of the file that this one is compared with (Around.against), once it's read.
	local against, other_text, stop_against = around.against, nil, nil --: is(other_text, Optional(Version)); is(stop_against, Optional(Function({}, {})))
	-- The colors of an earlier version of the text; nil: it has none.
	local colors_of = nil --: is(colors_of, Optional(Function({ Version }, { Optional(colorers.HighlightingSession) })))
	local function show_difference()
		local on = field
		if not on then return end
		-- Until the person has decided, theirs is what the file has.
		local content = other_text or since_commit and committed or s.theirs or s.given
		on:compare_with(content, nil, colors_of and colors_of(content) or nil)
	end
	local function now_given(content)
		--: is(content, Version)
		--: returns()
		s.given = content
		for i, one in ipairs(file.views) do
			if i == 1 then one.field:retain_content(content) end
			one.show()
		end
	end
	-- Marks what has changed since the last commit, or nothing.
	local function mark()
		local now, on, bytes = since, field, commit_bytes
		if not now or not on then return end
		local text = bytes and s.encoding.earlier(bytes)
		local content = text and fields.share_content(fields.create_content_from_text(text_files.read_as(text, s.form)), s.given) or nil
		committed = content
		on:mark_changes_since(content, now.later)
		if since_commit then
			if content then show_difference() else
				is_comparing, since_commit = false, false
				on:compare_with(nil)
			end
		end
		noted:record_change("unsaved")
	end
	local function follow_commit(at)
		--: is(at, String)
		--: returns()
		local now = since
		if not now or at == followed_at then return end
		local is_begun = followed_at ~= ""
		followed_at = at
		-- Not while the page is described that asks for it.
		now.later(function()
			if at ~= followed_at or is_closed then return end
			local stop = unfollow
			if stop then stop() end
			unfollow = nil
			if is_begun and commit_bytes then
				commit_bytes = nil
				mark()
			end
			if at == "" then return end
			unfollow = now.of(at, function(bytes)
				if is_closed or at ~= followed_at then return end
				commit_bytes = bytes
				mark()
			end)
		end)
	end
	local function is_changed()
		--: returns(Boolean)
		return field ~= nil and not field:has_content(s.given)
	end
	local function wrong(why)
		--: is(why, Optional(String))
		--: returns()
		s.trouble, s.is_unwritable = why, false
		noted:record_change("trouble")
	end
	-- Whoever closed it hears once nothing more is going to be written.
	local function settled()
		if s.coming then return end
		local all = s.closers
		s.closers = {}
		for _, tell in ipairs(all) do tell() end
	end
	local function conflict(content, said)
		--: is(content, Version); is(said, Optional(String))
		--: returns()
		s.theirs = content
		wrong(said or "Another app changed this file. Your changes aren't saved.")
		for _, one in ipairs(file.views) do one.show() end
	end
	local look_again
	-- is_once_more: it failed before.
	local function write(is_once_more)
		--: is(is_once_more, Boolean)
		--: returns()
		local content, applying, known, knows = typed(), s.applying, s.version, around.knows
		if s.coming then return end
		-- Another window can have read or written the file since.
		if known and knows then knows(known) end
		s.encoding.use(around)
		if applying then
			s.coming = content
			return applying.save(text_files.write(fields.get_version_text(content), s.form), function(ok, why)
				s.coming = nil
				if ok then
					now_given(content)
					wrong(nil)
					around.note()
					if not is_closed then around.show_message("Saved") end
					is_said = true
				else wrong(why) end
				if s.is_again then
					s.is_again = false
					look_again(nil, false)
				end
				settled()
			end)
		end
		s.coming, s.version = content, nil
		-- If this ends in the middle, the file is as it was, or as it is said here, and both were this program.
		around.note()
		s.encoding.replace(content, s.form, function(result, lacks_some)
			s.coming = nil
			-- Whatever the file is by now, this content can't be written.
			if result.discriminator ~= "done" and lacks_some then
				wrong("Not saved: " .. results.error_message_from_result(result))
				s.is_unwritable = true
				if s.is_again then
					s.is_again = false
					look_again(nil, false)
				end
				return settled()
			end
			-- Perhaps because it isn't any more what it was: then it depends on what is in it now.
			if result.discriminator ~= "done" then return look_again(results.error_message_from_result(result), is_once_more) end
			now_given(content)
			s.version = around.version and around.version()
			wrong(nil)
			around.note()
			if not is_closed then around.show_message("Saved") end
			is_said = true
			if s.is_again then
				s.is_again = false
				look_again(nil, false)
			end
			settled()
		end)
	end
	-- why: writing has just failed.
	-- is_read: it's another version by now.
	look_again = function(why, is_once_more, is_read)
		--: is(why, Optional(String)); is(is_once_more, Boolean); is(is_read, Optional(Boolean))
		--: returns()
		local other = file.views[1]
		if is_closed and other then return other.look_again(why, is_once_more, is_read) end
		if s.coming then
			s.is_again = true
			return
		end
		local before, is_still = s.version, around.is_still
		-- Most often it's this program that has changed it, or another file beside it was changed.
		if before and is_still and not why and not s.theirs and not s.trouble and not s.starts_over and not is_read then
			return is_still(before, function(so)
				if not so then return look_again(why, is_once_more, true) end
				local heard = s.hearers
				s.hearers = {}
				for _, hear in ipairs(heard) do hear(nil) end
				settled()
			end)
		end
		s.encoding.use(around)
		s.encoding.read(true, function(result, now)
			local still = file.views[1]
			if is_closed and still then return still.look_again(why, is_once_more, true) end
			if s.coming then
				s.is_again = true
				return
			end
			local heard = s.hearers
			s.hearers = {}
			for _, hear in ipairs(heard) do hear(result.discriminator ~= "done" and "Can't read the file." or nil) end
			if result.discriminator ~= "done" then wrong("Can't read the file: " .. results.error_message_from_result(result))
			elseif not now then
				s.theirs = s.theirs or fields.create_content_from_text("")
				wrong("Another app changed this file: it's no longer text.")
			else
				s.version = around.version and around.version()
				local mine, on, content, new_form = typed(), field, now.content, now.form
				if fields.is_same(content, mine) or fields.is_same(mine, s.given) then
					-- Nothing is here that isn't in the file.
					s.form, s.theirs = new_form, nil
					wrong(nil)
					if on and s.starts_over then
						on.edited_text:reset_text(fields.get_version_text(content))
						on:record_change()
					elseif on then on:update_content(content) end
					s.starts_over = false
					now_given(on and on:get_content() or content)
					if s.is_recoded then
						s.is_recoded = false
						for _, one in ipairs(file.views) do one.mark() end
					end
				elseif not fields.is_same(content, s.given) then
					local both, said = nil, nil --: is(both, Optional(String)); is(said, Optional(String))
					if join then both, said = join(fields.get_version_text(s.given), fields.get_version_text(mine), fields.get_version_text(content)) end
					if both and on then
						s.form, s.theirs = new_form, nil
						now_given(content)
						wrong(nil)
						on:update_text(both)
						around.show_message("Merged with another app's changes")
					else
						conflict(fields.share_content(content, s.given), said)
					end
				elseif why then
					-- What it had is there under another address, such as after it was moved.
					if not is_once_more then return write(true) end
					wrong("Not saved: " .. why)
				else
					s.theirs = nil
					wrong(nil)
					for _, one in ipairs(file.views) do one.show() end
				end
			end
			settled()
		end)
	end
	local can_write = around.viewed_part.can.replace == true
	local on = kept:get_text_field("text", { content = s.given, is_multiline = true, is_editable = can_write, now_ms = around.now_ms, on_text_changed = function()
		noted:record_change("unsaved")
		local applying, first = s.applying, file.views[1]
		if applying and first and first.field == field then applying.changed() end
		if s.is_unwritable and not is_changed() then wrong(nil) end
		if is_said then
			is_said = false
			around.show_message("")
		end
	end }, not is_first and file.views[1] and file.views[1].field or nil)
	field = on
	on:set_editable(false)
	local tool = { id = "text", usage_hint = "", is_active_after_undo = true, yields_escape = true, activate = function()
		on:set_editable(true)
		on:request_focus()
	end, finish = function() on:set_editable(false) end, cancel_current_operation = function() return false end } --: is(tool, way.Tool)
	local press = around.press
	if can_write and press then on.try_begin_editing = function() return press("text:double") end end
	on.edited_text.on_history_step_failed = function(is_forth) around.show_message((is_forth and "Can't redo typing: the stored text" or "Can't undo typing: the stored removed text") .. " can't be read.") end
	-- What was read from the journal is another string.
	if is_first then on:share_content_with(s.given) end
	-- Whether that was what the file had when it was here the last time.
	local function was(said, content)
		--: is(said, Optional(json.Json)); is(content, Version)
		--: returns(Boolean)
		return type(said) == "string" and text_files.is_of(said, content)
	end
	if is_first and is_changed() and not was(own.given, s.given) and not was(own.coming, s.given) then
		if was(own.given, typed()) then on:update_content(s.given) else conflict(s.given, nil) end
	end
	local function recoded()
		s.starts_over, s.is_recoded = true, true
		look_again(nil, false)
	end
	local own_view = { around = around, field = on, show = function() if is_comparing and not since_commit then show_difference() end end, mark = mark, is_changed = is_changed, recoded = recoded, look_again = look_again } --: is(own_view, View_)
	file.views[#file.views + 1] = own_view
		local language, outer = languages.find_language_by_file(coloring.languages, around.resource.name, begins)
	if language then
		local name, around_it = language.name, outer and outer.name
		on:set_highlighting_session(coloring.colorer.open_session(name, function(most) return fields.find_text_up_to(on:get_content(), most) end, around_it))
		colors_of = function(content)
			--: is(content, Version)
			--: returns(Optional(colorers.HighlightingSession))
			return coloring.colorer.open_session(name, function(most) return fields.find_text_up_to(content, most) end, around_it)
		end
	end
	local is_code = language ~= nil and not PROSE[language.name]
	if language and is_code then
		local code = { line_comment_marker = language.line_comment_marker, block_comment_markers = language.block_comment_markers, default_indentation = nil, block_words = language.block_words } --: is(code, fields.CodeOptions)
		on:set_code_options(code)
	end
	local outliner, outlined, name_here = coloring.outliner, coloring.outlined, language and language.name
	if outliner and outlined and name_here and languages.find_language_by_name(outlined(), name_here) then
		local reader = outliner --: is(reader, colorers.SyntaxHighlighter)
		on:set_outline_reader(function(told) return outlines.request_outline(reader, name_here, on:get_text(), on:get_byte_count(), told) end)
	end
	local folding, folds = on.folding, own.folds
	-- Only where the text is what it was then.
	if folding and type(folds) == "table" and folds.discriminator == "list" and own.shown == text_files.digest_of(typed()) then
		local these = {} --: is(these, List(Number))
		for _, at in ipairs(folds.items) do if type(at) == "number" then these[#these + 1] = at end end
		folding:restore_folds(these)
	else end
	local anchor, caret = own.anchor, own.caret
	if not (type(anchor) == "number" and type(caret) == "number" and on:select(anchor, caret)) and own.given == nil then on:select(0, 0) end
	local top, over = own.top, own.top_over
	if type(top) == "number" and type(over) == "number" and top > 0 then
		local begins = { line_start_byte = top, offset_from_viewport_top_px = over } --: is(begins, long.ScrollPosition)
		on.initial_scroll_position = begins
	end
	-- What differs from the file, shown in the text itself.
	local function compare(so, is_since)
		--: is(so, Boolean); is(is_since, Boolean)
		--: returns()
		is_comparing, since_commit = so, is_since
		if so then show_difference() else on:compare_with(nil) end
		-- What has the caret is never folded.
		if so then on:select_first_change() end
		noted:record_change("unsaved")
	end
	if against then
		local is_first_time = true
		stop_against = against.follow(function(bytes, why)
			if is_closed then return end
			local id = bytes and text_files.recognized(bytes, coloring.language)
			if not bytes or not id then
				return around.show_message("Can't compare with “" .. against.name .. "”: " .. (why ~= "" and why or "it isn't a text file."))
			end
			other_text = fields.share_content(fields.create_content_from_text((text_files.read((text_files.decoded(bytes, id))))), s.given)
			is_comparing = true
			show_difference()
			if is_first_time then on:select_first_change() end
			is_first_time = false
			noted:record_change("unsaved")
		end)
	elseif own.compares == true and is_changed() then
		is_comparing = true
		show_difference()
	end
	local applied = around.applied
	if applied and is_first then
		local function live()
			--: returns(fields.Field)
			return file.views[1] and file.views[1].field or on
		end
		local now = applied.open({ text = function() return live():get_text() end, set = function(text) live():update_text(text) end })
		s.applying = now
		local held = now.held
		if held and not is_changed() then on:update_text(held) end
		now.changed()
	end
	local shows = nil --: is(shows, Optional(elements.TextFieldDisplayOptions))
	local function top(sheet)
		--: is(sheet, looks.StyleSheet)
		--: returns(List(things.PageElement))
		noted:record_read("trouble")
		local out, now = s.encoding.top(sheet.trouble), s.trouble --: is(out, List(things.PageElement))
		local why = applied and applied.problem()
		if why then out[#out + 1] = { discriminator = "text", key = "problem", style_rule = sheet.trouble, text = why } end
		if now then out[#out + 1] = { discriminator = "text", key = "trouble", style_rule = sheet.trouble, text = now, live_region_politeness = "alert" } end
		local choices = {} --: is(choices, List(String))
		if s.theirs then
			noted:record_read("unsaved")
			choices[1], choices[2] = "keep_mine", "take_theirs"
			if not against then choices[#choices + 1] = is_comparing and "hide_changes" or "show_changes" end
		end
		if now and s.encoding.is_other() and is_changed() then choices[#choices + 1] = "save_as_utf8" end
		if #choices > 0 then
			local buttons = {} --: is(buttons, List(things.PageElement))
			for i, id in ipairs(choices) do buttons[i] = { discriminator = "button", key = id, style_rule = sheet.choice, text = around.label(id), press = function() around.run(id, { around.resource }) end } end
			out[#out + 1] = { discriminator = "group", key = "choices", style_rule = sheet.both, children = buttons }
		end
		return out
	end
	told({ tools = can_write and { tool } or nil, is_shared = file.at ~= "", field = on, saved = own, top = top, page = function(sheet, more)
		--: is(sheet, looks.StyleSheet); is(more, List(things.PageElement))
		local above, set = top(sheet), around.get_theme("text", around.resource).editor
		for _, one in ipairs(more) do above[#above + 1] = one end
		local numbers, guides, place = set.line_numbers.value, set.indent_guides.value, set.cursor_position.value
		if numbers == nil then numbers = is_code end
		if guides == nil then guides = is_code end
		if place == nil then place = is_code end
		follow_commit(set.change_markers.value and not around.is_derived and around.get_address() or "")
		-- The same table as long as nothing in it changes: elements.Shows is compared by identity.
		local now = { should_wrap_lines = set.wrap_lines.value, has_indentation_guides = guides, has_visible_whitespace = set.visible_whitespace.value, has_selection_match_highlights = set.selection_match_highlights.value, is_cursor_position_visible = place, is_cursor_position_always_visible = set.cursor_position_always_visible.value } --: is(now, elements.TextFieldDisplayOptions)
		local old = shows
		if not old or old.should_wrap_lines ~= now.should_wrap_lines or old.has_indentation_guides ~= now.has_indentation_guides or old.has_visible_whitespace ~= now.has_visible_whitespace or old.has_selection_match_highlights ~= now.has_selection_match_highlights or old.is_cursor_position_visible ~= now.is_cursor_position_visible or old.is_cursor_position_always_visible ~= now.is_cursor_position_always_visible then shows = now end
		return { title = around.resource.name, style_sheet = sheet, header_elements = above, main_element = { discriminator = "field", key = "text", accessible_name = around.resource.name, text_field = on, font_family = is_code and "fixed" or nil, tab_width = is_code and TAB or nil, should_indent_wrapped_lines = is_code, has_line_numbers = numbers, display_options = shows } }
	end, is_troubled = function()
		noted:record_read("trouble")
		return s.trouble ~= nil or #s.encoding.top(nil) > 0
	end, bytes = function() return text_files.write(on:get_text(), s.form) end, file_bytes = function() return text_files.write(fields.get_version_text(s.given), s.form) end, now = function(file, mine)
		--: is(file, String); is(mine, String)
		s.theirs = nil
		local in_it, new_form = text_files.read(file)
		s.form = new_form
		now_given(fields.create_content_from_text(in_it))
		local text = text_files.read_as(mine, s.form)
		wrong(nil)
		on:update_text(text)
		on:share_content_with(s.given)
		noted:record_change("unsaved")
	end, is_settled = function() return s.theirs == nil and s.coming == nil end, recoded = recoded, closing = function()
		if #file.views > 1 then return end
		local applying = s.applying
		if applying and applying.close(s.theirs == nil) then now_given(on:get_content()) end
		s.applying = nil
	end, close = function(tell)
		is_closed = true
		s.closers[#s.closers + 1] = tell
		on:set_highlighting_session(nil)
		on:set_help(nil)
		if stop_against then stop_against() end
		local stop, now = unfollow, since
		unfollow = nil
		if stop then stop() end
		if now then on:mark_changes_since(nil, now.later) end
		for i, one in ipairs(file.views) do if one == own_view then table.remove(file.views, i) break end end
		if #file.views > 0 then on:detach() else
			for i, one in ipairs(open_files) do if one == file then table.remove(open_files, i) break end end
		end
		settled()
	end, tell_unsaved_text_content = function()
		if not is_changed() then return nil end
		-- As it's shown at this moment, in the file's encoding.
		local bytes = s.encoding.bytes(text_files.write(on:get_text(), s.form))
		local shown = { name = around.resource.name, type = "text/plain", write = function(give) give(bytes) end, unsaved_content_identifier = "text " .. text_files.digest_of(on:get_content()) } --: is(shown, way.Given)
		return shown
	end, unsaved = function()
		noted:record_read("unsaved")
		noted:record_read("trouble")
		return is_changed()
	end, out = function(out)
		--: is(out, Map(String, json.Json))
		out.given = text_files.digest_of(is_taken and typed() or s.given)
		out.anchor, out.caret = on:get_selection()
		local top = on:find_scroll_position()
		if top then out.top, out.top_over = top.line_start_byte, top.offset_from_viewport_top_px end
		if is_comparing and not since_commit and not against then out.compares = true end
		local folding = on.folding
		if folding and #folding.folds > 0 then
			local folds = {} --: is(folds, List(json.Json))
			for i, at in ipairs(folding:list_folded_line_starts()) do folds[i] = at end
			out.folds = { discriminator = "list", items = folds }
			out.shown = text_files.digest_of(typed())
		end
		s.encoding.out(out)
		local now = s.coming
		if now then out.coming = text_files.digest_of(now) end
		return { discriminator = "object", fields = out }
	end, actions = function()
		noted:record_read("unsaved")
		local other, out, is_unsaved = s.theirs, {}, is_changed()
		--: is(out, List(invoking.Action))
		local function add(id, run)
			--: is(id, String); is(run, Function({}, {}))
			--: returns()
			out[#out + 1] = { id = id, required_parameters = {}, run = function(_, context)
				run()
				context.finish()
			end }
		end
		if other then
			-- What isn't chosen is one step back.
			local function choose(is_mine)
				--: is(is_mine, Boolean)
				--: returns()
				local mine = on:get_content()
				s.theirs = nil
				on:update_content(other)
				now_given(on:get_content())
				if is_mine then on:update_content(mine) end
				wrong(nil)
				around.note()
				if is_mine then write(false) end
			end
			add("save", function() around.show_message("Not saved. Choose a version first.") end)
			add("keep_mine", function() choose(true) end)
			add("take_theirs", function() choose(false) end)
		elseif is_unsaved then
			add("save", function() write(false) end)
			add("discard", function()
				on:update_content(s.given)
				around.note()
			end)
		end
		if against then -- It's what the window is for.
		elseif is_comparing then add("hide_changes", function() compare(false, false) end)
		else
			if is_unsaved then add("show_changes", function() compare(true, false) end) end
			local marks = on.change_marks
			if committed and marks and #marks.regions > 0 then add("show_changes_since_commit", function() compare(true, true) end) end
		end
		if not applied and not around.is_derived then s.encoding.actions(add) end
		if not other and s.encoding.is_other() and around.viewed_part.can.replace then add("save_as_utf8", function()
			s.encoding.to_utf8()
			write(false)
		end) end
		for _, one in ipairs(typing.list_available_commands(on)) do add(one.id, one.run) end
		if applied and is_unsaved and applied.problem() then
			add("copy_changes", function()
				local offered, gone = applied.copied(fields.get_version_text(s.given), on:get_text())
				if not offered then return around.show_message("Can't copy the changes: the file has a syntax error.") end
				around.copy(offered)
				around.show_message(#gone == 0 and "Changes copied" or "Changes copied. Also delete there: " .. table.concat(gone, ", "))
			end)
		end
		local save_as = around.save_as
		if save_as and not applied and not around.is_derived then
			local location_parameter = places.create_parameter(function() return around.resource.name end)
			out[#out + 1] = { id = "save_as", required_parameters = { location_parameter }, run = function(given, context)
				local location, invalid_location_reason = places.location_from_json(given.to)
				if not location then
					around.show_message("Not saved: " .. (invalid_location_reason or ""))
					return context.finish()
				end
				save_as({ location_parameter = location_parameter, action_arguments = given, chosen_location = location, create_new_item_content = function(_, on_created)
					on_created(s.encoding.bytes(text_files.write(on:get_text(), s.form)), "")
				end }, function(now) is_taken = now end, context.finish)
			end }
		end
		return out
	end, history = { text = "typing", can = function(is_forth)
		return on:can_undo_or_redo(is_forth)
	end, step = function(is_forth) return on:undo_or_redo(is_forth) end, steps = function()
		local done, undone = {}, {} --: is(done, List(way.OwnStep)); is(undone, List(way.OwnStep))
		for i, one in ipairs(on.edited_text.undo_stack) do done[i] = { of = one, text = step_text(one.edit_category) } end
		for i, one in ipairs(on.edited_text.redo_stack) do undone[i] = { of = one, text = step_text(one.edit_category) } end
		return done, undone
	end }, looked = function() look_again(nil, false) end, reload = function(done)
		s.hearers[#s.hearers + 1] = done
		look_again(nil, false)
	end })
end

function open(around, coloring, join, told, given_encoding)
	--: is(given_encoding, Optional(encoded.Encoded))
	--: is(around, way.ViewerContext); is(coloring, Coloring)
	--: is(join, Optional(Join)); is(told, Function({ Optional(Text) }, {}))
	--: returns()
	local size = around.viewed_part.value.size_bytes
	if type(size) == "number" and size > MOST_BYTES then return told(nil) end
	around.begins(function(begins) if begins.discriminator ~= "done" or not text_files.recognized(begins.value, coloring.language, way.BEGINS) then return told(nil) end
		local saved = around.saved_state
		local own = type(saved) == "table" and saved.discriminator == "object" and saved.fields or {} --: is(own, Map(String, json.Json))
		local at = around.get_address()
		local shares, there = not given_encoding and not around.is_derived, nil --: is(shares, Boolean); is(there, Optional(File))
		for _, one in ipairs(shares and open_files or {}) do
			local first = one.views[1]
			if (first and first.around.get_address() or one.at) == at then there = one break end
		end
		local file_state = there and there.state
		if there and file_state then
			local version, knows = file_state.version, around.knows
			if version and knows then knows(version) end
			return show(around, coloring, join, told, there, file_state, false, own, begins.value)
		elseif there then
			there.waiting[#there.waiting + 1] = function() open(around, coloring, join, told, nil) end
			return
		end
		if shares then
			there = { at = at, waiting = {}, views = {}, state = nil }
			open_files[#open_files + 1] = there
		end
		local begun = there
		local function forget()
			for i, one in ipairs(open_files) do if one == begun then table.remove(open_files, i) break end end
		end
		local function go_on()
			local waiting = begun and begun.waiting or {} --: is(waiting, List(Function({}, {})))
			if begun then begun.waiting = {} end
			for _, each in ipairs(waiting) do each() end
		end
		local encoding = given_encoding or encoded.new({ around = around, language = coloring.language, saved = own }) encoding.read(false, function(_, read)
		if not read then
			forget()
			told(nil)
			return go_on()
		end
		local file = begun or { at = shares and at or "", waiting = {}, views = {}, state = nil } --: is(file, File)
		local state = { given = read.content, form = read.form, coming = nil, theirs = nil, trouble = nil, is_again = false, is_unwritable = false, starts_over = false, version = around.version and around.version() or nil, hearers = {}, closers = {}, is_recoded = false, encoding = encoding, noted = changes.create_change_log(), applying = nil } --: is(state, State)
		file.state = state
		if not given_encoding then
			encoding.on(function() if file.views[1] then file.views[1].recoded() end end, function() return file.views[1] ~= nil and file.views[1].is_changed() end)
		end
		show(around, coloring, join, told, file, state, true, own, begins.value)
		go_on()
	end) end)
end

M.open, M.MOST_BYTES = open, MOST_BYTES

M.Since = Since
return M
