-- The state that only belongs to the UI: selections, scroll positions, unfinished input and the focus. It's stored by name and separately
-- from the elements, so it doesn't matter whether they currently exist. The get_… functions create an object on first use, and then always
-- return the same one for a name.
--
-- Two UIs that use the same names share selections and positions. For an independent view of the same content, use get_scoped_state.
local item_queries = require("ui.item_queries")
local list_selections = require("ui.choice")
local edits = require("text.edit")
local elements = require("ui.elements")
local text_fields = require("ui.text_field")
local controls = require("ui.control")
local plane_views = require("ui.zoomable_plane")
local scroll_positions = require("ui.scroll_position")
local interaction_states = require("ui.interaction_state")
local text_operations = require("unicode.text_operations")
local timer_queues = require("ui.timer")

local M = {}

-- The path of the focused element. is_focused_by_keyboard: it got the focus by Tab, so a focus indicator is shown.
--: SavedFocus = { path = String, is_focused_by_keyboard = Boolean }
-- Contains only tables, strings, numbers and booleans, and no passwords.
--: SavedUiState = {
--:   list_selections = Map(String, list_selections.SavedListSelection), scroll_positions = Map(String, scroll_positions.ScrollAnchor),
--:   text_fields = Map(String, text_fields.SavedFieldState), focus_by_scope = Map(String, SavedFocus), plane_views = Optional(Map(String, plane_views.SavedPlaneView)),
--: }

-- The state shared by all scopes. unused_saved_state, unused_saved_plane_views: loaded state that no element has requested yet.
--: UiStateStore = {
--:   plane_views = Map(String, plane_views.PlaneView), unused_saved_plane_views = Map(String, plane_views.SavedPlaneView), item_query_queue = item_queries.ItemQueryQueue, timer_queue = timer_queues.TimerQueue,
--:   unused_saved_state = SavedUiState, list_selections = Map(String, list_selections.ListSelection), scroll_positions = Map(String, scroll_positions.ScrollPosition), text_fields = Map(String, text_fields.Field),
--:   focus_by_scope = Map(String, SavedFocus), interaction_states = Map(String, interaction_states.InteractionState), on_field_edited = Optional(FieldEditCallback),
--: }
-- Receives the name of the field, the event as in text.edit's on_edit_history_changed, the edit, and the field. edit: nil from the text field of a
-- page, which keeps no edits.
--: FieldEditCallback = Function({ String, String, Optional(edits.Edit), text_fields.Field }, {})

local UiState = {}
UiState.__index = UiState

local function create_empty_saved_state()
	--: returns(SavedUiState)
	local selections_by_name, positions_by_name, fields_by_name, focus_by_scope = {}, {}, {}, {}
	--: is(selections_by_name, Map(String, list_selections.SavedListSelection))
	--: is(positions_by_name, Map(String, scroll_positions.ScrollAnchor))
	--: is(fields_by_name, Map(String, text_fields.SavedFieldState))
	--: is(focus_by_scope, Map(String, SavedFocus))
	return { list_selections = selections_by_name, scroll_positions = positions_by_name, text_fields = fields_by_name, focus_by_scope = focus_by_scope }
end

-- saved: a previous result of create_saved_state.
function M.new(saved)
	--: is(saved, Optional(SavedUiState))
	--: returns(UiState)
	local unused_saved_state, selections_by_name, positions_by_name, fields_by_name, focus_by_scope, states_by_scope, planes_by_name, unused_saved_plane_views = create_empty_saved_state(), {}, {}, {}, {}, {}, {}, {}
	--: is(planes_by_name, Map(String, plane_views.PlaneView))
	--: is(unused_saved_plane_views, Map(String, plane_views.SavedPlaneView))
	--: is(states_by_scope, Map(String, interaction_states.InteractionState))
	--: is(selections_by_name, Map(String, list_selections.ListSelection))
	--: is(positions_by_name, Map(String, scroll_positions.ScrollPosition))
	--: is(fields_by_name, Map(String, text_fields.Field))
	--: is(focus_by_scope, Map(String, SavedFocus))
	if saved then
		for name, value in pairs(saved.list_selections) do unused_saved_state.list_selections[name] = value end
		for name, value in pairs(saved.scroll_positions) do unused_saved_state.scroll_positions[name] = value end
		for name, value in pairs(saved.text_fields) do unused_saved_state.text_fields[name] = value end
		for name, value in pairs(saved.focus_by_scope) do focus_by_scope[name] = value end
		for name, value in pairs(saved.plane_views or {}) do unused_saved_plane_views[name] = value end
	end
	local store = { plane_views = planes_by_name, unused_saved_plane_views = unused_saved_plane_views, item_query_queue = item_queries.new(), timer_queue = timer_queues.new(), unused_saved_state = unused_saved_state, list_selections = selections_by_name, scroll_positions = positions_by_name, text_fields = fields_by_name, focus_by_scope = focus_by_scope, interaction_states = states_by_scope }
	--: is(store, UiStateStore)
	return setmetatable({ store = store, name_prefix = "" }, UiState)
end

-- Returns the same state with a prefix for all names.
function UiState:get_scoped_state(name)
	--: is(name, String)
	--: returns(UiState)
	return setmetatable({ store = self.store, name_prefix = self.name_prefix .. name .. "/" }, UiState)
end

function UiState:get_list_selection(name)
	--: is(name, String)
	--: returns(list_selections.ListSelection)
	local store = self.store
	name = self.name_prefix .. name
	local list_selection = store.list_selections[name]
	if not list_selection then
		list_selection = list_selections.new(store.unused_saved_state.list_selections[name])
		store.list_selections[name], store.unused_saved_state.list_selections[name] = list_selection, nil
	end
	return list_selection
end

function UiState:get_scroll_position(name)
	--: is(name, String)
	--: returns(scroll_positions.ScrollPosition)
	local store = self.store
	name = self.name_prefix .. name
	local scroll_position = store.scroll_positions[name]
	if not scroll_position then
		scroll_position = scroll_positions.new(store.unused_saved_state.scroll_positions[name])
		store.scroll_positions[name], store.unused_saved_state.scroll_positions[name] = scroll_position, nil
	end
	return scroll_position
end

-- Has to be called when a view is removed. Forgets its position if that is the start.
function UiState:release_scroll_position(name)
	--: is(name, String)
	--: returns()
	name = self.name_prefix .. name
	local scroll_position = self.store.scroll_positions[name]
	if scroll_position and scroll_position:is_at_start() then self.store.scroll_positions[name] = nil end
end

function UiState:get_plane_view(name)
	--: is(name, String)
	--: returns(plane_views.PlaneView)
	local store = self.store
	name = self.name_prefix .. name
	local plane_view = store.plane_views[name]
	if not plane_view then
		plane_view = plane_views.new(store.unused_saved_plane_views[name])
		store.plane_views[name], store.unused_saved_plane_views[name] = plane_view, nil
	end
	return plane_view
end

-- options.text is only used if there's no stored text. The field uses the callbacks of the last caller, so that it can be continued in
-- another UI.
-- linked_field: another field that shares its text with this one.
function UiState:get_text_field(name, options, linked_field)
	--: is(linked_field, Optional(text_fields.Field))
	--: is(name, String)
	--: is(options, text_fields.TextFieldOptions)
	--: returns(text_fields.Field)
	local store = self.store
	name = self.name_prefix .. name
	local field = store.text_fields[name]
	if not field then
		field = text_fields.new(options, not linked_field and store.unused_saved_state.text_fields[name] or nil, linked_field)
		if not options.is_password then
			local new_field = field
			new_field.edited_text.on_edit_history_changed = function(edit_event, edit)
				local on_field_edited = store.on_field_edited
				if on_field_edited then on_field_edited(name, edit_event, edit, new_field) end
			end
		end
		store.text_fields[name], store.unused_saved_state.text_fields[name] = field, nil
	else
		field:update_options(options)
	end
	return field
end

-- Sets the function that is called for each edit in a field, for recording it. It isn't called for passwords.
function UiState:set_field_edit_callback(on_field_edited)
	--: is(on_field_edited, FieldEditCallback)
	--: returns()
	self.store.on_field_edited = on_field_edited
end

-- Groups the changes of one gesture (ui.input, "Painting a value"). From "started" to "finished", fields record all changes to their text
-- as one undo step. "canceled" ends the gesture and undoes them; the caller has to restore everything else that it changed.
function UiState:set_stroke_phase(phase)
	--: is(phase, controls.StrokePhase)
	--: returns()
	for _, field in pairs(self.store.text_fields) do field.edited_text:set_edit_grouping(phase == "started", phase == "canceled") end
end

-- Returns the interaction state of this scope, which isn't saved.
function UiState:get_interaction_state()
	--: returns(interaction_states.InteractionState)
	local states_by_path = self.store.interaction_states
	local state = states_by_path[self.name_prefix] or interaction_states.new()
	states_by_path[self.name_prefix] = state
	return state
end

-- Returns the queue that all scopes share.
function UiState:get_item_query_queue()
	--: returns(item_queries.ItemQueryQueue)
	return self.store.item_query_queue
end

-- Returns the timers that all scopes share.
function UiState:get_timer_queue()
	--: returns(timer_queues.TimerQueue)
	return self.store.timer_queue
end

-- Creates the context of a part that contains a UI with this state inside another UI.
function UiState:create_nested_ui_context(is_quiet)
	--: is(is_quiet, Boolean)
	--: returns(elements.NestedUiContext)
	local ui_state = self
	return { set_stroke_phase = function(phase) ui_state:set_stroke_phase(phase) end, part_path = nil, is_quiet = is_quiet, get_scroll_position = function(name) return ui_state:get_scroll_position(name) end, discard_state = function(name) ui_state:release_scroll_position(name) end, interaction_state = ui_state:get_interaction_state(), timer_queue = ui_state:get_timer_queue(), item_query_queue = ui_state:get_item_query_queue() }
end

function UiState:get_focus()
	--: returns(Optional(SavedFocus))
	return self.store.focus_by_scope[self.name_prefix]
end

function UiState:set_focus(path, is_by_keyboard)
	--: is(path, Optional(String))
	--: is(is_by_keyboard, Boolean)
	--: returns()
	local focus = path and { path = path, is_focused_by_keyboard = is_by_keyboard } or nil
	--: is(focus, Optional(SavedFocus))
	self.store.focus_by_scope[self.name_prefix] = focus
end

-- Removes the entry with this name and those of the names inside it.
local function remove_entries_inside(entries_by_name, name)
	--: is(entries_by_name, Map(String, T))
	--: is(name, String)
	--: returns()
	local removed_names = {}
	--: is(removed_names, List(String))
	for entry_name in pairs(entries_by_name) do
		if entry_name == name or text_operations.starts_with(entry_name, name .. "/") then removed_names[#removed_names + 1] = entry_name end
	end
	for _, entry_name in ipairs(removed_names) do entries_by_name[entry_name] = nil end
end

-- Discards what is stored under this name and under the names inside it.
function UiState:discard_state(name)
	--: is(name, String)
	--: returns()
	name = self.name_prefix .. name
	local store = self.store
	remove_entries_inside(store.list_selections, name)
	remove_entries_inside(store.scroll_positions, name)
	remove_entries_inside(store.text_fields, name)
	remove_entries_inside(store.focus_by_scope, name)
	remove_entries_inside(store.interaction_states, name)
	remove_entries_inside(store.plane_views, name)
	remove_entries_inside(store.unused_saved_plane_views, name)
	remove_entries_inside(store.unused_saved_state.list_selections, name)
	remove_entries_inside(store.unused_saved_state.scroll_positions, name)
	remove_entries_inside(store.unused_saved_state.text_fields, name)
end

-- Creates the saved state without the text fields, whose texts can be long.
function UiState:create_saved_state_without_text_fields()
	--: returns(SavedUiState)
	local store, saved_state, plane_views_by_name, has_plane_views = self.store, create_empty_saved_state(), {}, false
	--: is(plane_views_by_name, Map(String, plane_views.SavedPlaneView))
	for name, value in pairs(store.unused_saved_plane_views) do plane_views_by_name[name], has_plane_views = value, true end
	for name, plane in pairs(store.plane_views) do
		if plane.fit_mode ~= "whole" then plane_views_by_name[name], has_plane_views = plane:create_saved_state(), true end
	end
	if has_plane_views then saved_state.plane_views = plane_views_by_name end
	for name, value in pairs(store.unused_saved_state.list_selections) do saved_state.list_selections[name] = value end
	for name, value in pairs(store.unused_saved_state.scroll_positions) do saved_state.scroll_positions[name] = value end
	for name, choice in pairs(store.list_selections) do
		if choice.active_key or choice.selected_count > 0 then saved_state.list_selections[name] = choice:create_saved_state() end
	end
	for name, scroll_position in pairs(store.scroll_positions) do
		if not scroll_position:is_at_start() then saved_state.scroll_positions[name] = scroll_position:get_scroll_anchor() end
	end
	for name, focus in pairs(store.focus_by_scope) do saved_state.focus_by_scope[name] = { path = focus.path, is_focused_by_keyboard = focus.is_focused_by_keyboard } end
	return saved_state
end

function UiState:create_saved_state()
	--: returns(SavedUiState)
	local store, saved_state = self.store, self:create_saved_state_without_text_fields()
	for name, value in pairs(store.unused_saved_state.text_fields) do saved_state.text_fields[name] = value end
	for name, field in pairs(store.text_fields) do saved_state.text_fields[name] = field:create_saved_state() end
	return saved_state
end

M.UiState = UiState

return M
