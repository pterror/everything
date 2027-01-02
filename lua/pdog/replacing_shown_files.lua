-- Shows another file in the windows of a file, after the other one took its place: a draft that became a file, or the other way around
-- (pdog.undoable_actions_for_drafts). Each window stays where it is.
--
--   create_shown_file_replacer(dependencies) -> ShownFileReplacer:
--     show_other_file_in_windows(from_address, to_address, replacement_state, on_shown): see ReplacementState of
--       pdog.undoable_actions_for_drafts. What the windows had of the first file is kept with that file, as if they were closed
local edited_texts = require("pdog.edited_texts")
local json = require("web.json")
local presentations = require("pdog.presentation")
--: local resource_windows = require("pdog.resource_window")
--: local undoable_actions_for_drafts = require("pdog.undoable_actions_for_drafts")
local values = require("web.json_validation")

local M = {}

--: local Json = json.Json
--: local ResourceWindow = resource_windows.ResourceWindow
-- list_windows_of_file(address): those that show the file itself, as it is now. open_file_window(address, state, into, on_opened): into: the window that it's shown in
-- instead of a new one, as ResourceWindow.again_here returns it. set_window_is_being_replaced(window, is_being_replaced): then it
-- isn't offered as a closed window once it closes. kept_file_states: by address.
--: ShownFileReplacerDependencies = {
--:   list_windows_of_file = Function({ String }, { List(ResourceWindow) }),
--:   open_file_window = Function({ String, Json, Optional(presentations.Presentation), ResourceWindow, Function({ Optional(ResourceWindow), String }, {}) }, {}),
--:   set_window_is_being_replaced = Function({ ResourceWindow, Boolean }, {}),
--:   window_replacements = resource_windows.WindowReplacements,
--:   kept_file_states = edited_texts.Written_,
--:   key_of_file_address = Function({ String }, { String }),
--:   report_replacement_problem = Function({ String }, {}),
--: }
--: is_data_type(ShownFileReplacerDependencies); extends(ShownFileReplacerDependencies, resource_windows.WindowReplacementsDependency); extends(ShownFileReplacerDependencies, ShownFileAccess)
-- What is kept of files, and the windows that show them.
--: ShownFileAccess = {
--:   list_windows_of_file = Function({ String }, { List(ResourceWindow) }),
--:   kept_file_states = edited_texts.Written_,
--:   key_of_file_address = Function({ String }, { String }),
--: }
--: is_data_type(ShownFileAccess); extends(ShownFileAccess, FileKeyDependency)
--: FileKeyDependency = { key_of_file_address = Function({ String }, { String }) }
--: is_data_type(FileKeyDependency)
--: local ShownFileReplacer = undoable_actions_for_drafts.ShownFileReplacer

-- Of a window's state, what belongs to the window and not to the file that it shows.
local WINDOW_FIELDS = { "session", "place", "w", "h", "preview_grew", "visits", "steps", "tab_settings" } --: is(WINDOW_FIELDS, List(String))
-- Steps for Undo are about the file that they were done with.
local FILE_HISTORY_FIELDS = { "done", "undone" } --: is(FILE_HISTORY_FIELDS, List(String))

local function fields_of(state)
	--: is(state, Optional(Json))
	--: returns(Map(String, Json))
	local copied = {} --: is(copied, Map(String, Json))
	if state ~= nil then for name, value in pairs(values.expect_fields(state)) do copied[name] = value end end
	return copied
end

local function json_object(fields)
	--: is(fields, Map(String, Json))
	--: returns(Json)
	return { discriminator = "object", fields = fields }
end

function M.create_shown_file_replacer(dependencies)
	--: is(dependencies, ShownFileReplacerDependencies)
	--: returns(ShownFileReplacer)
	local kept_file_states = dependencies.kept_file_states

	return { show_other_file_in_windows = function(from_address, to_address, replacement_state, on_shown)
		local from_key, to_key = dependencies.key_of_file_address(from_address), dependencies.key_of_file_address(to_address)
		local windows = dependencies.list_windows_of_file(from_address)
		if replacement_state == "unsaved changes of this file" then
			kept_file_states.settle()
			for field_name, text in pairs(kept_file_states.texts(from_key)) do kept_file_states.adopt(to_key, field_name, text) end
			local state_of_closed_window = kept_file_states.before(from_key)
			if #windows == 0 and state_of_closed_window ~= nil then
				local fields = fields_of(state_of_closed_window)
				for _, name in ipairs(FILE_HISTORY_FIELDS) do fields[name] = nil end
				fields.at = to_address
				kept_file_states.closed(to_key, json_object(fields), kept_file_states.is_unsaved(from_key), true)
			end
		end
		local function replace(window, on_replaced)
			--: is(window, ResourceWindow); is(on_replaced, Function({}, {}))
			--: returns()
			local window_state, state = fields_of(window.serialize_state()), {} --: is(state, Map(String, Json))
			-- What is kept of a file is how it was in its usual view.
			local kept_state = replacement_state == "kept state of other file" and not window.requested_viewer_id and kept_file_states.before(to_key) or nil
			if replacement_state == "unsaved changes of this file" then
				for name, value in pairs(window_state) do state[name] = value end
				for _, name in ipairs(FILE_HISTORY_FIELDS) do state[name] = nil end
			elseif kept_state ~= nil then state = fields_of(kept_state) end
			for _, name in ipairs(WINDOW_FIELDS) do state[name] = window_state[name] end
			state.at = to_address
			local into = window.again_here()
			dependencies.set_window_is_being_replaced(window, true)
			dependencies.window_replacements.begin_replacement(window)
			dependencies.open_file_window(to_address, json_object(state), into, window, function(new_window, why)
				if not new_window then
					dependencies.set_window_is_being_replaced(window, false)
					dependencies.report_replacement_problem(why)
				else
					if kept_state ~= nil then kept_file_states.took(to_key) end
					if not into then window.close() end
				end
				dependencies.window_replacements.finish_replacement(window, new_window, false)
				on_replaced()
			end)
		end
		local function replace_from(i)
			--: is(i, Number)
			--: returns()
			local window = windows[i]
			if not window then return on_shown() end
			-- A file that was just moved is being shown again at its new address.
			dependencies.window_replacements.run_in_current_window(window, function(current_window) replace(current_window, function() replace_from(i + 1) end) end)
		end
		replace_from(1)
	end }
end

return M
