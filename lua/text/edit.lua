-- A text that is being edited, without its layout: the text, what is selected, and what can be undone. Needs no fonts. text.editor shows
-- it.
--
-- All positions are byte offsets, from 0. The editor moves the caret by grapheme clusters, but nothing here checks where a position is. A
-- selection is what is between anchor and caret. There can be several, which never overlap. The last one is the main one: the anchor, caret
-- and affinity of the text are those of it.
local pieces = require("text.piece_tree")

local M = {}

local max, min = math.max, math.min

-- Adjacent edits of the same category that are closer together than this are undone together.
local MAX_MERGE_INTERVAL_MS = 1000
local MAX_UNDO_STEPS = 500
local MAX_CACHED_BYTES = 2 ^ 20
-- From this length on, a text that only undo needs is kept as a TextSource. LuaJIT returns the memory of strings of 128 KB and more to the
-- system.
local MIN_SOURCE_BYTES = 262144

-- A long text that only undo or redo needs. read_text_range(start_byte, end_byte): Returns nil if it can't be read any more. At first the
-- source has the text itself. pdog.journal, which saves the edits, replaces the function with one that reads the file, so that the text
-- isn't in memory. All copies of an edit share the source.
local TextSource = {} --: is_interface(TextSource)
TextSource.byte_count = {} --: is_interface_field(TextSource.byte_count, Number)
function TextSource.read_text_range(start_byte, end_byte)
	--: is(start_byte, Number); is(end_byte, Number)
	--: returns(Optional(String))
end
-- A replacement of the bytes from start_byte to before end_byte of the current text.
--: EditedRange = { start_byte = Number, end_byte = Number, inserted_text = String }
-- What an edit replaces at one position. pos: In the text before the edit. In the undo and redo stacks, a text of at least MIN_SOURCE_BYTES
-- is in removed_source or inserted_source, and "" here.
--: TextReplacement = { pos = Number, removed = String, inserted = String, removed_source = Optional(TextSource), inserted_source = Optional(TextSource) }
-- affinity: "down" or "up", for a caret where a line is wrapped. nil: "down". preferred_x: The x that the caret keeps while it moves up and
-- down.
--: Selection = { anchor = Number, caret = Number, affinity = Optional(String), preferred_x = Optional(Number) }
-- Everything that is needed to continue editing later. Later edits don't change it.
--: SavedTextState = { content = pieces.PieceTree, anchor = Number, caret = Number, affinity = String, undo_stack = List(Edit), redo_stack = List(Edit) }
-- replacements: At least one, in the order of the text, without overlaps. edit_category: Consecutive edits of the categories "type",
-- "delete_before" and "delete_after" are undone together, those of any other separately. Saved edits contain it.
--: Edit = { edit_category = String, replacements = List(TextReplacement), selections_before = List(Selection), selections_after = List(Selection), edited_at_ms = Number }
-- Takes start_byte, end_byte and the inserted text.
--: TextChangeCallback = Function({ Number, Number, String }, {})
-- What shows the text. on_before_change(): The text or the selection may change now. on_text_replaced(start_byte, end_byte, inserted_text):
-- Called after each replacement, also of an undo. on_content_shared(content): The text is the same, but shares more memory with others.
local TextView = {} --: is_interface(TextView)
function TextView.on_before_change()
	--: returns()
end
function TextView.on_text_replaced(start_byte, end_byte, inserted_text)
	--: is(start_byte, Number); is(end_byte, Number); is(inserted_text, String)
	--: returns()
end
TextView.on_content_shared = {} --: is_interface_field(TextView.on_content_shared, Optional(Function({ pieces.PieceTree }, {})))

local function collapse_line_breaks(text)
	--: is(text, String)
	--: returns(String)
	return (text:gsub("\r\n", " "):gsub("[\r\n\v\f]", " "):gsub("\194\133", " "):gsub("\226\128[\168\169]", " "))
end

M.collapse_line_breaks = collapse_line_breaks

-- The text as one string. content: The version that it is the text of.
--: CachedText = { content = pieces.PieceTree, text = String }
-- Collects edits that are undone as one. edit: What they are combined to so far, which is on the undo stack.
--: EditGroup = { edit = Optional(Edit) }

local Text = {}
Text.__index = Text

local function copy_selections(selections)
	--: is(selections, List(Selection))
	--: returns(List(Selection))
	local copy = {}
	--: is(copy, List(Selection))
	for i, one in ipairs(selections) do copy[i] = { anchor = one.anchor, caret = one.caret } end
	return copy
end

local function move_to_source(text, source)
	--: is(text, String); is(source, Optional(TextSource))
	--: returns(String, Optional(TextSource))
	if source or #text < MIN_SOURCE_BYTES then return text, source end
	local new_source = { byte_count = #text, read_text_range = function(from, to) return text:sub(from + 1, to) end } --: is(new_source, TextSource)
	return "", new_source
end
-- Returns nil if the source can't be read any more.
local function read_whole_text(text, source)
	--: is(text, String); is(source, Optional(TextSource))
	--: returns(Optional(String))
	if source then return source.read_text_range(0, source.byte_count) end
	return text
end

local function copy_edits(edits)
	--: is(edits, List(Edit))
	--: returns(List(Edit))
	local copy = {}
	--: is(copy, List(Edit))
	for i, e in ipairs(edits) do
		local replacements = {}
		--: is(replacements, List(TextReplacement))
		for j, one in ipairs(e.replacements) do replacements[j] = { pos = one.pos, removed = one.removed, inserted = one.inserted, removed_source = one.removed_source, inserted_source = one.inserted_source } end
		copy[i] = { edit_category = e.edit_category, replacements = replacements, edited_at_ms = e.edited_at_ms, selections_before = copy_selections(e.selections_before), selections_after = copy_selections(e.selections_after) }
	end
	return copy
end

local function create_text(options)
	--: Options = { text = Optional(String), content = Optional(pieces.PieceTree), multiline = Optional(Boolean), password = Optional(Boolean), can_change = Optional(Boolean), now_ms = Function({}, { Number }), saved_state = Optional(SavedTextState) }
	--: is_data_type(Options)
	--: is(options, Options)
	--: returns(Text)
	local saved_state = options.saved_state
	local multiline, password = options.multiline or false, options.password or false
	local content = saved_state and saved_state.content or options.content or pieces.from_text(options.text or "")
	if not multiline then content = pieces.from_text(collapse_line_breaks(pieces.get_text(content))) end
	local view = nil
	--: is(view, Optional(TextView))
	local on_edit_history_changed = nil
	--: is(on_edit_history_changed, Optional(Function({ String, Optional(Edit) }, {})))
	local on_history_step_failed = nil --: is(on_history_step_failed, Optional(Function({ Boolean }, {})))
	local change_callbacks = {}
	--: is(change_callbacks, List(TextChangeCallback))
	-- is_step_closed is true, because the times of saved edits are from another clock.
	local cached_text = nil --: is(cached_text, Optional(CachedText))
	local edit_group = nil --: is(edit_group, Optional(EditGroup))
	local linked_texts = {} --: is(linked_texts, List(Text))
	local end_byte = content.byte_count
	local anchor, caret, affinity = saved_state and saved_state.anchor or end_byte, saved_state and saved_state.caret or end_byte, saved_state and saved_state.affinity or "down"
	local selected = { { anchor = anchor, caret = caret, affinity = affinity } }
	--: is(selected, List(Selection))
	return setmetatable({ edit_group = edit_group, content = content, cached_text = cached_text, anchor = anchor, caret = caret, affinity = affinity, selected = selected, multiline = multiline, password = password, can_change = options.can_change ~= false, is_fixed = options.can_change == false, now_ms = options.now_ms,
		undo_stack = copy_edits(saved_state and saved_state.undo_stack or {}), redo_stack = copy_edits(saved_state and saved_state.redo_stack or {}), is_step_closed = true, view = view, on_edit_history_changed = on_edit_history_changed, on_history_step_failed = on_history_step_failed, change_callbacks = change_callbacks, linked_texts = linked_texts }, Text)
end

-- The stacks are the same tables in all linked texts, so they are only ever changed in place.

-- Returns another view of the same text, with its own selections, can_change, callbacks and view, but with the same content and the same
-- undo and redo stacks. on_edit_history_changed is only called on the one where something was done.
function Text:create_linked_text()
	--: returns(Text)
	local linked_text = create_text({ content = self.content, multiline = self.multiline, password = self.password, can_change = self.can_change, now_ms = self.now_ms, saved_state = nil })
	linked_text.is_fixed = self.is_fixed
	linked_text.undo_stack, linked_text.redo_stack, linked_text.shared_content, linked_text.cached_text = self.undo_stack, self.redo_stack, self.shared_content, self.cached_text
	local linked_texts = self.linked_texts
	if #linked_texts == 0 then linked_texts[1] = self end
	linked_texts[#linked_texts + 1] = linked_text
	linked_text.linked_texts = linked_texts
	linked_text:select(0, 0)
	return linked_text
end

-- Ends the link to the other texts. This one keeps its content and copies of the stacks.
function Text:detach()
	--: returns()
	for i, one in ipairs(self.linked_texts) do if one == self then table.remove(self.linked_texts, i) break end end
	local no_linked_texts = {} --: is(no_linked_texts, List(Text))
	self.linked_texts, self.undo_stack, self.redo_stack = no_linked_texts, copy_edits(self.undo_stack), copy_edits(self.redo_stack)
end

-- Sets the content of this and all linked texts, and notifies nobody. Other modules may only set an equal text, such as one that shares
-- more memory.
function Text:set_content(content)
	--: is(content, pieces.PieceTree)
	--: returns()
	self.content = content
	for _, one in ipairs(self.linked_texts) do one.content = content end
end

local function clear_edits(edits)
	--: is(edits, List(Edit))
	--: returns()
	while #edits > 0 do table.remove(edits) end
end

-- Options:
--   text, content: The text, as a string or as a tree. Empty by default.
--   saved_state: From create_saved_state. Replaces text and content.
--   multiline: If false, line breaks in everything that is inserted become spaces.
--   password: selected_text and create_saved_state return nil.
--
-- Callbacks that can be set on the result:
--   on_edit_history_changed(history_change, edit): For saving the edits. "new": This edit was added. "more": The last edit was extended and
--     is this one now. "undo", "redo": This edit was undone or redone. "anew": The text was reset, and the edit means nothing.
--   on_history_step_failed(is_redo): A step couldn't be undone or redone, because its long text can't be read any more. Nothing has
--   changed.
M.new = create_text

function Text:length()
	--: returns(Number)
	return self.content.byte_count
end

function Text:get_text_range(start_byte, end_byte)
	--: is(start_byte, Number); is(end_byte, Number)
	--: returns(String)
	return pieces.get_text_range(self.content, start_byte, end_byte)
end

-- Returns the whole text as one string. For a text of more than MAX_CACHED_BYTES this copies it each time after an edit, because keeping
-- the string would take the memory twice.
function Text:text()
	--: returns(String)
	local cached_text, content = self.cached_text, self.content
	if cached_text and cached_text.content == content then return cached_text.text end
	local text = pieces.get_text(content)
	if #text <= MAX_CACHED_BYTES then self.cached_text = { content = content, text = text } else self.cached_text = nil end
	return text
end

-- Each time makes another list, so that a callback can end its subscription while the callbacks are called.
-- Calls the callback after each replacement, also of an undo, whether the text is shown or not. For an edit with several replacements, the
-- last one comes first, and `content` has all of them already. Returns a function that ends the subscription.
function Text:subscribe_to_changes(callback)
	--: is(callback, TextChangeCallback)
	--: returns(Function({}, {}))
	local function list_other_callbacks()
		local callbacks = {} --: is(callbacks, List(TextChangeCallback))
		for _, one in ipairs(self.change_callbacks) do if one ~= callback then callbacks[#callbacks + 1] = one end end
		return callbacks
	end
	local callbacks = list_other_callbacks()
	callbacks[#callbacks + 1] = callback
	self.change_callbacks = callbacks
	return function() self.change_callbacks = list_other_callbacks() end
end

-- Returns nil for a password, which must never be saved.
function Text:create_saved_state()
	--: returns(Optional(SavedTextState))
	if self.password then return nil end
	local saved_state = { content = self.content, anchor = self.anchor, caret = self.caret, affinity = self.affinity,
		undo_stack = copy_edits(self.undo_stack), redo_stack = copy_edits(self.redo_stack) }
	--: is(saved_state, SavedTextState)
	return saved_state
end

local function notify_edit_history_changed(self, history_change, edit)
	--: is(self, Text)
	--: is(history_change, String)
	--: is(edit, Edit)
	--: returns()
	local callback = self.on_edit_history_changed
	if callback then callback(history_change, edit) end
end

local function notify_before_change(self)
	--: is(self, Text)
	--: returns()
	local view = self.view
	if view then view.on_before_change() end
end
-- For changes of the text itself, which all linked texts show.
local function notify_all_before_change(self)
	--: is(self, Text)
	--: returns()
	notify_before_change(self)
	for _, one in ipairs(self.linked_texts) do if one ~= self then notify_before_change(one) end end
end

-- Sets whether a person can change the text. If not, type_text, paste, compose and move_selected_text do nothing, but the program can still
-- change it with all other functions. is_fixed is true if the text was created with can_change = false.
function Text:set_can_change(can_change)
	--: is(can_change, Boolean)
	--: returns()
	notify_before_change(self)
	self.can_change = can_change
end

-- Returns the start and the end of the main selection.
function Text:selection()
	--: returns(Number, Number)
	return min(self.anchor, self.caret), max(self.anchor, self.caret)
end

-- Merges selections that overlap. Returns them in the order of the text, except for the main one, which is last.
local function merge_overlapping_selections(selections)
	--: is(selections, List(Selection))
	--: returns(List(Selection))
	if #selections == 1 then return selections end
	local main_selection, sorted, merged_selections = selections[#selections], {}, {}
	--: is(sorted, List(Selection))
	--: is(merged_selections, List(Selection))
	for i, one in ipairs(selections) do sorted[i] = one end
	table.sort(sorted, function(a, b)
		--: is(a, Selection)
		--: is(b, Selection)
		local x, y = min(a.anchor, a.caret), min(b.anchor, b.caret)
		if x ~= y then return x < y end
		return max(a.anchor, a.caret) < max(b.anchor, b.caret)
	end)
	local last_selection = nil
	--: is(last_selection, Optional(Selection))
	for _, one in ipairs(sorted) do
		local start_byte, end_byte = min(one.anchor, one.caret), max(one.anchor, one.caret)
		local last_start_byte, last_end_byte = last_selection and min(last_selection.anchor, last_selection.caret) or 0, last_selection and max(last_selection.anchor, last_selection.caret) or 0
		if last_selection and (start_byte < last_end_byte or start_byte == last_end_byte and (start_byte == end_byte or last_start_byte == last_end_byte)) then
			local a, b, is_back = last_start_byte, max(last_end_byte, end_byte), one.caret < one.anchor
			if last_start_byte == last_end_byte then is_back = one.caret < one.anchor elseif start_byte == end_byte then is_back = last_selection.caret < last_selection.anchor end
			local merged_selection = { anchor = is_back and b or a, caret = is_back and a or b, affinity = one.affinity }
			--: is(merged_selection, Selection)
			if last_selection == main_selection or one == main_selection then main_selection = merged_selection end
			merged_selections[#merged_selections], last_selection = merged_selection, merged_selection
		else
			merged_selections[#merged_selections + 1], last_selection = one, one
		end
	end
	local selections_with_main_last = {}
	--: is(selections_with_main_last, List(Selection))
	for _, one in ipairs(merged_selections) do if one ~= main_selection then selections_with_main_last[#selections_with_main_last + 1] = one end end
	if main_selection then selections_with_main_last[#selections_with_main_last + 1] = main_selection end
	return selections_with_main_last
end

local function set_selections(self, selections)
	--: is(self, Text)
	--: is(selections, List(Selection))
	--: returns()
	local selected = merge_overlapping_selections(selections)
	local main_selection = selected[#selected]
	if main_selection then self.selected, self.anchor, self.caret, self.affinity = selected, main_selection.anchor, main_selection.caret, main_selection.affinity or "down" end
end

-- Returns all selections in the order of the text.
function Text:list_selections_in_order()
	--: returns(List(Selection))
	local selections = {}
	--: is(selections, List(Selection))
	for i, one in ipairs(self.selected) do selections[i] = one end
	table.sort(selections, function(a, b)
		--: is(a, Selection)
		--: is(b, Selection)
		return min(a.anchor, a.caret) < min(b.anchor, b.caret)
	end)
	return selections
end

-- Returns the selected texts, joined by line breaks, or nil if nothing is selected or it is a password.
function Text:selected_text()
	--: returns(Optional(String))
	if self.password then return nil end
	local selected_texts = {}
	--: is(selected_texts, List(String))
	for _, one in ipairs(self:list_selections_in_order()) do
		if one.anchor ~= one.caret then selected_texts[#selected_texts + 1] = self:get_text_range(min(one.anchor, one.caret), max(one.anchor, one.caret)) end
	end
	if #selected_texts == 0 then return nil end
	return table.concat(selected_texts, "\n")
end

function Text:select(anchor, caret, affinity)
	--: is(anchor, Number)
	--: is(caret, Number)
	--: is(affinity, Optional(String))
	--: returns()
	self:select_ranges({ { anchor = anchor, caret = caret, affinity = affinity } })
end

-- The last selection becomes the main one.
function Text:select_ranges(selections)
	--: is(selections, List(Selection))
	--: returns()
	notify_before_change(self)
	set_selections(self, selections)
	-- Edits before and after a change of the selection are undone separately.
	self.is_step_closed = true
end

function Text:select_all()
	--: returns()
	self:select(0, self:length())
end

local function starts_with_space(text)
	--: is(text, String)
	--: returns(Boolean)
	return text:find("^%s") ~= nil
end

-- Returns whether the edit continues the last one in each of its positions, so that both are undone together.
local function continues_edit(edit, last_edit)
	--: is(edit, Edit)
	--: is(last_edit, Edit)
	--: returns(Boolean)
	if edit.edit_category ~= last_edit.edit_category or edit.edited_at_ms - last_edit.edited_at_ms >= MAX_MERGE_INTERVAL_MS or #edit.replacements ~= #last_edit.replacements then return false end
	for _, one in ipairs(last_edit.replacements) do if one.removed_source or one.inserted_source then return false end end
	-- By how much the replacements of the last edit before a position have moved it.
	local offset_shift = 0
	for i, one in ipairs(edit.replacements) do
		local last_replacement = last_edit.replacements[i]
		if not last_replacement then return false end
		local last_position = last_replacement.pos + offset_shift
		if edit.edit_category == "type" then
			if one.pos ~= last_position + #last_replacement.inserted or starts_with_space(last_replacement.inserted:sub(-1)) and not starts_with_space(one.inserted) then return false end
		elseif edit.edit_category == "delete_before" then
			if one.pos + #one.removed ~= last_position then return false end
		elseif edit.edit_category ~= "delete_after" or one.pos ~= last_position then return false end
		offset_shift = offset_shift + #last_replacement.inserted - #last_replacement.removed
	end
	return true
end

-- Returns the replacements of an edit that does what last_edit and then `edit` did. Returns nil if they touch each other or one of them has
-- a long text.
local function combine_replacements(last_edit, edit)
	--: is(last_edit, Edit)
	--: is(edit, Edit)
	--: returns(Optional(List(TextReplacement)))
	local last_replacements, combined_replacements, next_index = last_edit.replacements, {}, 1 --: is(combined_replacements, List(TextReplacement))
	for _, one in ipairs(last_replacements) do if one.removed_source or one.inserted_source then return nil end end
	-- By how much the replacements of the last edit before a position have moved it.
	local offset_shift = 0
	for _, one in ipairs(edit.replacements) do
		if one.removed_source or one.inserted_source or #one.removed >= MIN_SOURCE_BYTES or #one.inserted >= MIN_SOURCE_BYTES then return nil end
		local last_replacement = last_replacements[next_index]
		while last_replacement and last_replacement.pos + offset_shift + #last_replacement.inserted < one.pos do
			combined_replacements[#combined_replacements + 1], offset_shift, next_index = last_replacement, offset_shift + #last_replacement.inserted - #last_replacement.removed, next_index + 1
			last_replacement = last_replacements[next_index]
		end
		if last_replacement and last_replacement.pos + offset_shift <= one.pos + #one.removed then return nil end
		combined_replacements[#combined_replacements + 1] = { pos = one.pos - offset_shift, removed = one.removed, inserted = one.inserted }
	end
	for j = next_index, #last_replacements do combined_replacements[#combined_replacements + 1] = last_replacements[j] end
	return combined_replacements
end

local function record_edit(self, edit)
	--: is(self, Text)
	--: is(edit, Edit)
	--: returns()
	clear_edits(self.redo_stack)
	local undo_stack = self.undo_stack
	local last_edit = undo_stack[#undo_stack]
	local edit_group = self.edit_group
	local combined_replacements = edit_group and last_edit and edit_group.edit == last_edit and combine_replacements(last_edit, edit)
	if edit_group and last_edit and combined_replacements then
		last_edit.replacements, last_edit.selections_after, last_edit.edited_at_ms = combined_replacements, edit.selections_after, edit.edited_at_ms
		notify_edit_history_changed(self, "more", last_edit)
	elseif last_edit and not edit_group and not self.is_step_closed and continues_edit(edit, last_edit) then
		for i, own in ipairs(last_edit.replacements) do
			local replacement = edit.replacements[i]
			if replacement and edit.edit_category == "type" then
				own.inserted = own.inserted .. replacement.inserted
			elseif replacement and edit.edit_category == "delete_before" then
				own.pos, own.removed = own.pos - #replacement.removed, replacement.removed .. own.removed
			elseif replacement then
				own.removed = own.removed .. replacement.removed
			end
		end
		last_edit.selections_after, last_edit.edited_at_ms = edit.selections_after, edit.edited_at_ms
		notify_edit_history_changed(self, "more", last_edit)
	else
		-- A new list, because this one belongs to the caller.
		local replacements = {} --: is(replacements, List(TextReplacement))
		for i, one in ipairs(edit.replacements) do
			local removed, removed_held = move_to_source(one.removed, one.removed_source)
			local inserted, inserted_held = move_to_source(one.inserted, one.inserted_source)
			replacements[i] = { pos = one.pos, removed = removed, inserted = inserted, removed_source = removed_held, inserted_source = inserted_held }
		end
		edit.replacements = replacements
		undo_stack[#undo_stack + 1] = edit
		if #undo_stack > MAX_UNDO_STEPS then table.remove(undo_stack, 1) end
		if edit_group then edit_group.edit = edit end
		notify_edit_history_changed(self, "new", edit)
	end
	self.is_step_closed = false
end

-- Returns where a position is after these ranges were replaced, the last one first. An insertion exactly at the position goes after it.
local function map_offset(edited_ranges, offset)
	--: is(edited_ranges, List(EditedRange)); is(offset, Number)
	--: returns(Number)
	for i = #edited_ranges, 1, -1 do
		local edited_range = edited_ranges[i]
		if edited_range and offset >= edited_range.end_byte and offset > edited_range.start_byte then offset = offset + #edited_range.inserted_text - (edited_range.end_byte - edited_range.start_byte)
		elseif edited_range and offset > edited_range.start_byte then offset = edited_range.start_byte end
	end
	return offset
end

-- Applies the replacements, or undoes them, and sets the selections. Returns false, without having changed anything, if a long text can't
-- be read.
local function apply_replacements(self, replacements, is_undo, selections)
	--: is(self, Text)
	--: is(replacements, List(TextReplacement))
	--: is(is_undo, Boolean)
	--: is(selections, List(Selection))
	--: returns(Boolean)
	-- All ranges refer to the current text and are replaced from the last to the first, so that none moves another.
	local edited_ranges, offset_shift = {}, 0
	--: is(edited_ranges, List(EditedRange))
	local has_long_text = false
	for i, one in ipairs(replacements) do
		local removed_text, removed_source, inserted_text, inserted_source = one.removed, one.removed_source, one.inserted, one.inserted_source
		if is_undo then removed_text, removed_source, inserted_text, inserted_source = inserted_text, inserted_source, removed_text, removed_source end
		local removed_byte_count, whole_inserted_text = removed_source and removed_source.byte_count or #removed_text, read_whole_text(inserted_text, inserted_source)
		if not whole_inserted_text then return false end
		has_long_text = has_long_text or #whole_inserted_text >= MIN_SOURCE_BYTES
		edited_ranges[i] = { start_byte = one.pos + offset_shift, end_byte = one.pos + offset_shift + removed_byte_count, inserted_text = whole_inserted_text }
		if is_undo then offset_shift = offset_shift + removed_byte_count - #whole_inserted_text end
	end
	local content = self.content
	for i = #edited_ranges, 1, -1 do
		local edited_range = edited_ranges[i]
		if edited_range then content = pieces.replace_text_range(content, edited_range.start_byte, edited_range.end_byte, edited_range.inserted_text) end
	end
	-- A text that was read back is another string than the equal one that shared_content may still have.
	local shared_content = self.shared_content
	if shared_content and has_long_text then content = pieces.share_pieces(content, shared_content) end
	self:set_content(content)
	set_selections(self, selections)
	for _, one in ipairs(self.linked_texts) do
		if one ~= self then
			local moved_selections = {} --: is(moved_selections, List(Selection))
			for i, each in ipairs(one.selected) do moved_selections[i] = { anchor = map_offset(edited_ranges, each.anchor), caret = map_offset(edited_ranges, each.caret), affinity = each.affinity } end
			set_selections(one, moved_selections)
			-- Whatever is typed there next is undone separately.
			one.is_step_closed = true
		end
	end
	local function notify_text_replaced(text)
		--: is(text, Text)
		--: returns()
		local view, change_callbacks = text.view, text.change_callbacks
		for i = #edited_ranges, 1, -1 do
			local edited_range = edited_ranges[i]
			if edited_range then
				-- The view comes last, because its layout uses what some of the callbacks update, such as what is bold.
				for _, hear in ipairs(change_callbacks) do hear(edited_range.start_byte, edited_range.end_byte, edited_range.inserted_text) end
				if view then view.on_text_replaced(edited_range.start_byte, edited_range.end_byte, edited_range.inserted_text) end
			end
		end
		local on_content_shared = view and view.on_content_shared
		if on_content_shared and has_long_text then on_content_shared(content) end
	end
	notify_text_replaced(self)
	-- A new list, because a callback can detach one of the texts.
	local other_texts = {} --: is(other_texts, List(Text))
	for _, one in ipairs(self.linked_texts) do if one ~= self then other_texts[#other_texts + 1] = one end end
	for _, one in ipairs(other_texts) do notify_text_replaced(one) end
	return true
end

-- Returns whether the content has the text of the source at this position.
local function has_source_text_at(content, offset, source)
	--: is(content, pieces.PieceTree); is(offset, Number); is(source, TextSource)
	--: returns(Boolean)
	if offset + source.byte_count > content.byte_count then return false end
	for from = 0, source.byte_count - 1, MAX_CACHED_BYTES do
		local chunk_end = min(from + MAX_CACHED_BYTES, source.byte_count)
		if source.read_text_range(from, chunk_end) ~= pieces.get_text_range(content, offset + from, offset + chunk_end) then return false end
	end
	return true
end
-- Returns whether the replacements are in the order of the text, and what they remove is there.
local function do_replacements_fit(content, replacements)
	--: is(content, pieces.PieceTree)
	--: is(replacements, List(TextReplacement))
	--: returns(Boolean)
	local end_byte = 0
	for _, one in ipairs(replacements) do
		local removed, removed_source = one.removed, one.removed_source
		if one.pos < end_byte then return false end
		if removed_source then
			if not has_source_text_at(content, one.pos, removed_source) then return false end
		elseif one.pos + #removed > content.byte_count or pieces.get_text_range(content, one.pos, one.pos + #removed) ~= removed then return false end
		end_byte = one.pos + (removed_source and removed_source.byte_count or #removed)
	end
	return #replacements > 0
end

-- Returns the content from before this edit, which has to be the last one that was applied to it. If a long
-- removed text can't be read any more, it is missing from the result.
function M.undo_edit_in_content(content, edit)
	--: is(content, pieces.PieceTree)
	--: is(edit, Edit)
	--: returns(pieces.PieceTree)
	-- From the first to the last, so that everything before each position is already as it was.
	for _, one in ipairs(edit.replacements) do
		local inserted_source = one.inserted_source
		content = pieces.replace_text_range(content, one.pos, one.pos + (inserted_source and inserted_source.byte_count or #one.inserted), read_whole_text(one.removed, one.removed_source) or "")
	end
	return content
end

-- Replaces one range. Without anchor and caret, the caret goes after the inserted text.
function Text:replace(start_byte, end_byte, inserted_text, edit_category, anchor, caret)
	--: is(start_byte, Number)
	--: is(end_byte, Number)
	--: is(edit_category, String)
	--: is(inserted_text, String)
	--: is(anchor, Optional(Number))
	--: is(caret, Optional(Number))
	--: returns()
	notify_before_change(self)
	local removed = self:get_text_range(start_byte, end_byte)
	local new_selection = { anchor = anchor or start_byte + #inserted_text, caret = caret or start_byte + #inserted_text }
	--: is(new_selection, Selection)
	if removed == inserted_text then
		if inserted_text ~= "" then self:select(new_selection.anchor, new_selection.caret) end
		return
	end
	self:replace_ranges({ { pos = start_byte, removed = removed, inserted = inserted_text } }, edit_category, { new_selection })
end

-- Makes several replacements as one edit, which is undone as one. Raises an error if they don't fit the text.
function Text:replace_ranges(replacements, edit_category, selections_after)
	--: is(replacements, List(TextReplacement))
	--: is(edit_category, String)
	--: is(selections_after, List(Selection))
	--: returns()
	if not do_replacements_fit(self.content, replacements) then error("an edit of another text", 2) end
	notify_all_before_change(self)
	local selections_before = copy_selections(self.selected)
	apply_replacements(self, replacements, false, selections_after)
	record_edit(self, { replacements = replacements, selections_before = selections_before, selections_after = copy_selections(self.selected), edit_category = edit_category, edited_at_ms = self.now_ms() })
end

-- Applies an edit that was saved earlier, as a step of its own. Raises an error if it doesn't fit the text.
function Text:replay_edit(edit)
	--: is(edit, Edit)
	--: returns()
	if not do_replacements_fit(self.content, edit.replacements) then error("an edit of another text", 0) end
	notify_all_before_change(self)
	if not apply_replacements(self, edit.replacements, false, edit.selections_after) then error("a text that can't be read", 0) end
	self.is_step_closed = true
	record_edit(self, edit)
	self.is_step_closed = true
end

local function insert_text(self, text, edit_category)
	--: is(self, Text)
	--: is(text, String)
	--: returns()
	if not self.can_change then return end
	if self.multiline then text = text:gsub("\r\n", "\n") else text = collapse_line_breaks(text) end
	local texts = { text }
	--: is(texts, List(String))
	if edit_category == "paste" and #self.selected > 1 then
		local lines = {}
		--: is(lines, List(String))
		for line in (text:gsub("\n$", "") .. "\n"):gmatch("(.-)\n") do lines[#lines + 1] = line end
		if #lines == #self.selected then texts = lines end
	end
	self:replace_selections(texts, edit_category)
end

-- Replaces each selection, in the order of the text, by the text with its index, or by the first one if there is none.
function Text:replace_selections(texts, edit_category)
	--: is(texts, List(String))
	--: is(edit_category, String)
	--: returns()
	local replacements, selections_after, offset_shift = {}, {}, 0
	--: is(replacements, List(TextReplacement))
	--: is(selections_after, List(Selection))
	local main_selection, main_index = self.selected[#self.selected], 1
	for i, one in ipairs(self:list_selections_in_order()) do
		local start_byte, end_byte = min(one.anchor, one.caret), max(one.anchor, one.caret)
		local text = texts[i] or texts[1] or ""
		if start_byte < end_byte or text ~= "" then replacements[#replacements + 1] = { pos = start_byte, removed = self:get_text_range(start_byte, end_byte), inserted = text } end
		local caret = start_byte + offset_shift + #text
		selections_after[i], offset_shift = { anchor = caret, caret = caret }, offset_shift + #text - (end_byte - start_byte)
		if one == main_selection then main_index = i end
	end
	local main_selection_after = selections_after[main_index]
	if #replacements == 0 or not main_selection_after then return end
	table.remove(selections_after, main_index)
	selections_after[#selections_after + 1] = main_selection_after
	self:replace_ranges(replacements, edit_category, selections_after)
end

-- Moves the selected text and selects it there, as one undo step. Does nothing if there are several selections.
function Text:move_selected_text(target_offset)
	--: is(target_offset, Number)
	--: returns()
	local start_byte, end_byte = self:selection()
	if not self.can_change or #self.selected > 1 or target_offset >= start_byte and target_offset <= end_byte then return end
	local moved_text = self:get_text_range(start_byte, end_byte)
	local removal, insertion = { pos = start_byte, removed = moved_text, inserted = "" }, { pos = target_offset, removed = "", inserted = moved_text } --: is(removal, TextReplacement); is(insertion, TextReplacement)
	local new_start_byte = target_offset < start_byte and target_offset or target_offset - #moved_text
	self:replace_ranges(target_offset < start_byte and { insertion, removal } or { removal, insertion }, "paste", { { anchor = new_start_byte, caret = new_start_byte + #moved_text } })
end

-- Replaces the selections. Consecutive typing is undone one word at a time.
function Text:type_text(text)
	--: is(text, String)
	--: returns()
	insert_text(self, text, "type")
end

-- Replaces the selections, as an undo step of its own. If there are as many lines as selections, each gets one line.
function Text:paste(text)
	--: is(text, String)
	--: returns()
	insert_text(self, text, "paste")
end

-- Replaces the selections with text from an input method, as an undo step of its own.
function Text:compose(text)
	--: is(text, String)
	--: returns()
	insert_text(self, text, "ime")
end

-- Replaces the whole text, as one edit.
function Text:set_text(text)
	--: is(text, String)
	--: returns()
	if not self.multiline then text = collapse_line_breaks(text) end
	self:replace(0, self:length(), text, "set")
end

-- Replaces the whole text, and clears the undo and redo stacks.
function Text:reset_text(text)
	--: is(text, String)
	--: returns()
	self:set_text(text)
	self:select(0, 0)
	local last_edit = self.undo_stack[#self.undo_stack]
	clear_edits(self.undo_stack)
	clear_edits(self.redo_stack)
	self.is_step_closed = true
	if last_edit then notify_edit_history_changed(self, "anew", last_edit) end
end

-- Sets a version of the text that is in memory anyway, such as that of the file. Text that undo brings back then shares its memory, which
-- also makes comparing the two fast. nil: none.
function Text:set_shared_content(content)
	--: is(content, Optional(pieces.PieceTree))
	--: returns()
	self.shared_content = content
	for _, one in ipairs(self.linked_texts) do one.shared_content = content end
end

local function notify_history_step_failed(self, is_redo)
	--: is(self, Text); is(is_redo, Boolean)
	--: returns()
	local callback = self.on_history_step_failed
	if callback then callback(is_redo) end
end

function Text:undo()
	--: returns()
	notify_all_before_change(self)
	local edit = table.remove(self.undo_stack)
	if not edit then return end
	if not apply_replacements(self, edit.replacements, true, edit.selections_before) then
		self.undo_stack[#self.undo_stack + 1] = edit
		return notify_history_step_failed(self, false)
	end
	self.is_step_closed = true
	self.redo_stack[#self.redo_stack + 1] = edit
	notify_edit_history_changed(self, "undo", edit)
end

-- While this is on, all edits that don't touch each other are combined to one, which is undone as one, whatever their category and time.
-- For several changes of one gesture. should_undo_group: Undoes that edit, if it is still the last one. Linked texts share this.
function Text:set_edit_grouping(is_grouping, should_undo_group)
	--: is(is_grouping, Boolean)
	--: is(should_undo_group, Boolean)
	--: returns()
	local old_group, new_group = self.edit_group, is_grouping and { edit = nil } or nil --: is(new_group, Optional(EditGroup))
	self.edit_group = new_group
	for _, one in ipairs(self.linked_texts) do one.edit_group = new_group end
	local grouped_edit = old_group and old_group.edit
	if should_undo_group and grouped_edit and self.undo_stack[#self.undo_stack] == grouped_edit then self:undo() end
end

function Text:redo()
	--: returns()
	notify_all_before_change(self)
	local edit = table.remove(self.redo_stack)
	if not edit then return end
	if not apply_replacements(self, edit.replacements, false, edit.selections_after) then
		self.redo_stack[#self.redo_stack + 1] = edit
		return notify_history_step_failed(self, true)
	end
	self.is_step_closed = true
	self.undo_stack[#self.undo_stack + 1] = edit
	notify_edit_history_changed(self, "redo", edit)
end

M.Text = Text

M.TextSource = TextSource
M.TextView = TextView

return M
