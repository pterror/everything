-- Converts the saved state of ui.persistent_state to JSON and back, for programs that keep it until the next start.
--
-- The names in the JSON are those of files that users already have, so they stay as they are, even where the names in Lua have changed.
local choices = require("ui.choice")
local edits = require("text.edit")
local fields = require("ui.text_field")
local json = require("web.json")
local keeping = require("ui.persistent_state")
local places = require("ui.scroll_position")
local planes = require("ui.zoomable_plane")
local values = require("web.json_validation")

local M = {}

--: local Json = json.Json
--: Fields = Map(String, Json)

local function object_from_fields(named_values)
	--: is(named_values, Fields)
	--: returns(Json)
	return { discriminator = "object", fields = named_values }
end
local function list_from_items(items)
	--: is(items, List(Json))
	--: returns(Json)
	return { discriminator = "list", items = items }
end
local function list_from_strings(strings)
	--: is(strings, List(String))
	--: returns(Json)
	local items = {} --: is(items, List(Json))
	for i, text in ipairs(strings) do items[i] = text end
	return list_from_items(items)
end

local function text_or_nil(value)
	--: is(value, Optional(Json))
	--: returns(Optional(String))
	return type(value) == "string" and value or nil
end
local function number_or_nil(value)
	--: is(value, Optional(Json))
	--: returns(Optional(Number))
	return type(value) == "number" and value or nil
end
local function read_texts(value)
	--: is(value, Optional(Json))
	--: returns(List(String))
	local strings = {} --: is(strings, List(String))
	for i, item in ipairs(values.expect_items(value)) do strings[i] = values.expect_text(item) end
	return strings
end

local function write_selections(selections)
	--: is(selections, List(edits.Selection))
	--: returns(Json)
	local items = {} --: is(items, List(Json))
	for _, selection in ipairs(selections) do
		items[#items + 1] = selection.anchor
		items[#items + 1] = selection.caret
	end
	return list_from_items(items)
end
-- Whether what an edit needs can still be read.
local function is_there(edit)
	--: is(edit, edits.Edit)
	--: returns(Boolean)
	local function can(text_source)
		--: is(text_source, Optional(edits.TextSource))
		--: returns(Boolean)
		return not text_source or text_source.read_text_range(text_source.byte_count - 1, text_source.byte_count) ~= nil
	end
	for _, replacement in ipairs(edit.replacements) do if not can(replacement.removed_source) or not can(replacement.inserted_source) then return false end end
	return true
end
-- An edit: [kind, at, [pos, removed, inserted, of the next change, …], [anchor, caret, …] before, the same after]
-- text_sources: gets the long texts that only undo needs, and there is the number of bytes in place of each. Without it, they are written
-- like the others.
local function write_edits(edit_history, text_sources)
	--: is(edit_history, List(edits.Edit)); is(text_sources, Optional(List(edits.TextSource)))
	--: returns(Json)
	local items = {} --: is(items, List(Json))
	local function write_text(text, text_source)
		--: is(text, String); is(text_source, Optional(edits.TextSource))
		--: returns(Json)
		if not text_source then return text end
		if not text_sources then return text_source.read_text_range(0, text_source.byte_count) or "" end
		text_sources[#text_sources + 1] = text_source
		return text_source.byte_count
	end
	-- Those before one that can't be undone or redone any more can't be either.
	local first_usable_index = 1
	for i, edit in ipairs(edit_history) do if not is_there(edit) then first_usable_index = i + 1 end end
	for i = first_usable_index, #edit_history do
		local edit = edit_history[i]
		if not edit then break end
		local parts = {} --: is(parts, List(Json))
		for _, replacement in ipairs(edit.replacements) do
			parts[#parts + 1] = replacement.pos
			parts[#parts + 1] = write_text(replacement.removed, replacement.removed_source)
			parts[#parts + 1] = write_text(replacement.inserted, replacement.inserted_source)
		end
		items[#items + 1] = list_from_items({ edit.edit_category, edit.edited_at_ms, list_from_items(parts), write_selections(edit.selections_before), write_selections(edit.selections_after) })
	end
	return list_from_items(items)
end
M.write_edits = write_edits
local function read_selections(value)
	--: is(value, Optional(Json))
	--: returns(List(edits.Selection))
	local items, selections = values.expect_items(value), {} --: is(selections, List(edits.Selection))
	for i = 1, #items, 2 do selections[#selections + 1] = { anchor = values.expect_number(items[i]), caret = values.expect_number(items[i + 1]) } end
	if #selections == 0 then error("an edit without a selection", 0) end
	return selections
end
-- take(bytes): the next of the texts that write_edits() put in text_sources.
local function read_edits(value, take)
	--: is(value, Optional(Json)); is(take, Optional(Function({ Number }, { edits.TextSource })))
	--: returns(List(edits.Edit))
	local edit_history = {} --: is(edit_history, List(edits.Edit))
	local function read_text(text_value)
		--: is(text_value, Optional(Json))
		--: returns(String, Optional(edits.TextSource))
		if type(text_value) == "number" and take then return "", take(text_value) end
		return values.expect_text(text_value), nil
	end
	for _, edit_value in ipairs(values.expect_items(value)) do
		local edit_items = values.expect_items(edit_value)
		if type(edit_items[3]) == "string" then
			-- The format until December 2026, when an edit had a single change.
			edit_history[#edit_history + 1] = { edit_category = values.expect_text(edit_items[1]), replacements = { { pos = values.expect_number(edit_items[2]), removed = values.expect_text(edit_items[3]), inserted = values.expect_text(edit_items[4]) } },
				selections_before = { { anchor = values.expect_number(edit_items[5]), caret = values.expect_number(edit_items[6]) } }, selections_after = { { anchor = values.expect_number(edit_items[7]), caret = values.expect_number(edit_items[8]) } }, edited_at_ms = values.expect_number(edit_items[9]) }
		else
			local replacement_items, parts = values.expect_items(edit_items[3]), {} --: is(parts, List(edits.TextReplacement))
			for j = 1, #replacement_items, 3 do
				local removed, removed_held = read_text(replacement_items[j + 1])
				local inserted, inserted_held = read_text(replacement_items[j + 2])
				parts[#parts + 1] = { pos = values.expect_number(replacement_items[j]), removed = removed, inserted = inserted, removed_source = removed_held, inserted_source = inserted_held }
			end
			if #parts == 0 then error("an edit without a place", 0) end
			edit_history[#edit_history + 1] = { edit_category = values.expect_text(edit_items[1]), replacements = parts, selections_before = read_selections(edit_items[4]), selections_after = read_selections(edit_items[5]), edited_at_ms = values.expect_number(edit_items[2]) }
		end
	end
	return edit_history
end
M.read_edits = read_edits

function M.write(saved)
	--: is(saved, keeping.SavedUiState)
	--: returns(Json)
	local by_choice, by_place, by_field, by_focus, by_plane = {}, {}, {}, {}, {}
	--: is(by_choice, Fields); is(by_place, Fields); is(by_field, Fields); is(by_focus, Fields); is(by_plane, Fields)
	for name, list_selection in pairs(saved.list_selections) do
		local named_values = { keys = list_from_strings(list_selection.selected_keys) } --: is(named_values, Fields)
		if list_selection.active_key then named_values.active = list_selection.active_key end
		if list_selection.range_start_key then named_values.from = list_selection.range_start_key end
		by_choice[name] = object_from_fields(named_values)
	end
	for name, scroll_position in pairs(saved.scroll_positions) do
		local named_values = { index = scroll_position.item_index, offset = scroll_position.item_offset_px } --: is(named_values, Fields)
		if scroll_position.item_key then named_values.key = scroll_position.item_key end
		if scroll_position.horizontal_offset_px then named_values.x = scroll_position.horizontal_offset_px end
		by_place[name] = object_from_fields(named_values)
	end
	for name, text_field in pairs(saved.text_fields) do
		by_field[name] = object_from_fields({ text = fields.get_version_text(text_field.content), anchor = text_field.anchor, caret = text_field.caret, affinity = text_field.affinity, done = write_edits(text_field.undo_stack), undone = write_edits(text_field.redo_stack) })
	end
	for name, saved_focus in pairs(saved.focus_by_scope) do by_focus[name] = object_from_fields({ path = saved_focus.path, by_key = saved_focus.is_focused_by_keyboard }) end
	for name, saved_plane_view in pairs(saved.plane_views or {}) do
		local named_values = { scale = saved_plane_view.scale } --: is(named_values, Fields)
		if saved_plane_view.fit_mode then named_values.fits = saved_plane_view.fit_mode end
		by_plane[name] = object_from_fields(named_values)
	end
	return object_from_fields({ choices = object_from_fields(by_choice), places = object_from_fields(by_place), fields = object_from_fields(by_field), focus = object_from_fields(by_focus), planes = object_from_fields(by_plane) })
end

-- Reads the entries that are valid.
local function read_entries(value, name, read_entry)
	--: is(value, Json)
	--: is(name, String)
	--: is(read_entry, Function({ Fields }, { T }))
	--: returns(Map(String, T))
	local entries = {} --: is(entries, Map(String, T))
	pcall(function()
		for key, entry_value in pairs(values.expect_fields(values.expect_fields(value)[name])) do
			local is_valid, entry = pcall(function() return read_entry(values.expect_fields(entry_value)) end)
			if is_valid and entry ~= nil then entries[key] = entry end
		end
	end)
	return entries
end

-- Returns the valid parts of the JSON and leaves out everything else.
function M.read(value)
	--: is(value, Json)
	--: returns(keeping.SavedUiState)
	return {
		list_selections = read_entries(value, "choices", function(entry_fields)
			local saved_list_selection = { selected_keys = read_texts(entry_fields.keys), active_key = text_or_nil(entry_fields.active), range_start_key = text_or_nil(entry_fields.from) } --: is(saved_list_selection, choices.SavedListSelection)
			return saved_list_selection
		end),
		scroll_positions = read_entries(value, "places", function(entry_fields)
			local saved_scroll_position = { item_key = text_or_nil(entry_fields.key), item_index = values.expect_number(entry_fields.index), item_offset_px = values.expect_number(entry_fields.offset), horizontal_offset_px = number_or_nil(entry_fields.x) } --: is(saved_scroll_position, places.ScrollAnchor)
			return saved_scroll_position
		end),
		text_fields = read_entries(value, "fields", function(entry_fields)
			local saved_field_state = { content = fields.create_content_from_text(values.expect_text(entry_fields.text)), anchor = values.expect_number(entry_fields.anchor), caret = values.expect_number(entry_fields.caret), affinity = values.expect_text(entry_fields.affinity), undo_stack = read_edits(entry_fields.done), redo_stack = read_edits(entry_fields.undone) }
			--: is(saved_field_state, fields.SavedFieldState)
			return saved_field_state
		end),
		focus_by_scope = read_entries(value, "focus", function(entry_fields)
			local saved_focus = { path = values.expect_text(entry_fields.path), is_focused_by_keyboard = values.expect_boolean(entry_fields.by_key) } --: is(saved_focus, keeping.SavedFocus)
			return saved_focus
		end),
		plane_views = read_entries(value, "planes", function(entry_fields)
			local fit_mode = text_or_nil(entry_fields.fits)
			local saved_plane_view = { fit_mode = fit_mode and planes.find_fit_mode(fit_mode), scale = values.expect_number(entry_fields.scale) } --: is(saved_plane_view, planes.SavedPlaneView)
			return saved_plane_view
		end),
	}
end

return M
