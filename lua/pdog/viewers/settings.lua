-- Shows which settings a file or folder is shown with that differ from the defaults, and which layer each comes from. They can be removed there or moved to another layer. Also turns presets on and off, and changes the order of the layers (docs/settings.md, "Layers").
local cascades = require("pdog.settings_cascade")
local changes = require("object_store.change_tracking")
local controls = require("ui.control")
local declared = require("data.declared")
local settings_editors = require("pdog.settings_editor")
local settings_overview = require("pdog.settings_overview")
local text_operations = require("unicode.text_operations")
local things = require("ui.page_description")
local way = require("pdog.viewer")
--: local settings_subjects = require("pdog.settings_subjects_of_windows")

local M = {}

-- are_dark_colors_shown: whether settings for the dark or the light color scheme count.
--: SettingsViewerDependencies = {
--:   settings_subjects_of_windows = settings_subjects.SettingsSubjectsOfWindows,
--:   settings_editor = settings_editors.SettingsEditor,
--:   are_dark_colors_shown = Function({}, { Boolean }),
--: }
-- The viewers of settings, for those who list all viewers.
--: SettingsViewersDependency = { settings_viewers = List(way.Viewer) }
--: is_data_type(SettingsViewersDependency)
--: is_data_type(SettingsViewerDependencies); extends(SettingsViewerDependencies, settings_subjects.SettingsSubjectsOfWindowsDependency); extends(SettingsViewerDependencies, settings_editors.SettingsEditorDependency)

local WINDOW_WIDTH_PX, WINDOW_HEIGHT_PX = 800, 800

local function create_choices(keys, name_by_key)
	--: is(keys, List(String)); is(name_by_key, Map(String, String))
	--: returns(controls.ItemSource)
	return { count_items = function() return #keys end, find_key_at = function(index) return keys[index] end, find_index_of = function(key)
		for index, one_key in ipairs(keys) do if one_key == key then return index, true end end
		return nil, false
	end, get_name = function(key) return name_by_key[key] or key end }
end

local function key_of_layer(settings_layer)
	--: is(settings_layer, cascades.SettingsLayer)
	--: returns(String)
	return table.concat(settings_layer.layer_kinds, "+")
end

-- One for files and one for folders.
function M.create_settings_viewers(dependencies)
	--: is(dependencies, SettingsViewerDependencies)
	--: returns(List(way.Viewer))
	local settings_editor = dependencies.settings_editor
	local function open(viewer_context, on_view_opened)
		--: is(viewer_context, way.ViewerContext); is(on_view_opened, Function({ Optional(way.View) }, {}))
		--: returns()
		local change_log, message = changes.create_change_log(), ""
		local resource = viewer_context.resource
		local new_preset_name_field = viewer_context.kept:get_text_field("new preset name", { now_ms = viewer_context.now_ms })

		-- changes_or_nil, error_message: as pdog.settings_overview returns them. change_text: as undo names it.
		local function change(subject, changes_or_nil, error_message, change_text)
			--: is(subject, settings_editors.SettingsSubject); is(changes_or_nil, Optional(settings_overview.SettingsDocumentChanges)); is(error_message, String); is(change_text, String)
			--: returns(Boolean)
			local step = nil --: is(step, Optional(settings_editors.SettingsChangeStep))
			if changes_or_nil then step, error_message = settings_editor.change_documents(changes_or_nil, subject, nil) end
			message = error_message
			change_log:record_change("message")
			if not step or not changes_or_nil then return false end
			local is_tab_changed = false
			for _, document_change in ipairs(changes_or_nil) do is_tab_changed = is_tab_changed or document_change.settings_document_id == cascades.SETTINGS_OF_TAB_ID end
			local made_step = step
			viewer_context.did({ text = change_text,
				-- A change that is undone after a restart would be made in the tab of this view.
				kept = not is_tab_changed and function() return made_step.serialize_settings_change(change_text) end or nil,
				back = function(on_undone) on_undone(made_step.undo_settings_change()) end, forth = function(on_redone) on_redone(made_step.redo_settings_change()) end })
			return true
		end

		local function create_page()
			--: returns(things.Page)
			change_log:record_read("message")
			local sheet = viewer_context.get_theme("interface", resource).settings_of_item
			local title = "Settings of " .. resource.name
			local children = {} --: is(children, List(things.PageElement))
			local function add(element)
				--: is(element, things.PageElement)
				--: returns()
				children[#children + 1] = element
			end
			local function add_note(key, text)
				--: is(key, String); is(text, String)
				--: returns()
				add({ discriminator = "text", key = key, style_rule = sheet.note, text = text })
			end
			local subject = dependencies.settings_subjects_of_windows.find_settings_subject(resource.address)
			if not subject then
				return { title = title, style_sheet = sheet, header_elements = {}, main_element = { discriminator = "text", key = "closed", text = "Open “" .. resource.name .. "” to see its settings here." } }
			end
			local resolved_settings = settings_editor.resolve_settings(subject)
			local subject_type_name = subject.subject_type_name
			local function describe(settings_layer)
				--: is(settings_layer, cascades.SettingsLayer)
				--: returns(String)
				return settings_editors.describe_settings_layer(settings_layer, subject_type_name)
			end
			local function describe_table(layer_table)
				--: is(layer_table, settings_editors.SettingsLayerTable)
				--: returns(String)
				local color_scheme = layer_table.table_names[#layer_table.table_names]
				local is_for_color_scheme = color_scheme ~= nil and #layer_table.table_names == 2 and (color_scheme == "dark" or color_scheme == "light")
				return describe(layer_table.settings_layer) .. (is_for_color_scheme and ", only with " .. (color_scheme or "") .. " colors" or "")
			end
			-- choose(settings_layer): gets one of the offered layers.
			local function create_layer_choice(key, accessible_name, offered_layers, current_key, current_name, choose)
				--: is(key, String); is(accessible_name, String); is(offered_layers, List(cascades.SettingsLayer)); is(current_key, String); is(current_name, String); is(choose, Function({ cascades.SettingsLayer }, {}))
				--: returns(things.PageElement)
				local keys, name_by_key, layer_by_key = {}, {}, {} --: is(keys, List(String)); is(name_by_key, Map(String, String)); is(layer_by_key, Map(String, cascades.SettingsLayer))
				for _, settings_layer in ipairs(offered_layers) do
					local layer_key = key_of_layer(settings_layer)
					keys[#keys + 1], name_by_key[layer_key], layer_by_key[layer_key] = layer_key, describe(settings_layer), settings_layer
				end
				if not name_by_key[current_key] then keys[#keys + 1], name_by_key[current_key] = current_key, current_name end
				return { discriminator = "one_of", key = key, style_rule = sheet.layer, accessible_name = accessible_name, item_source = create_choices(keys, name_by_key), selected_key = current_key, set_selected_key = function(layer_key)
					local chosen_layer = layer_by_key[layer_key]
					if chosen_layer and layer_key ~= current_key then choose(chosen_layer) end
				end }
			end

			add({ discriminator = "text", key = "message", text = message, live_region_politeness = "status" })
			if resolved_settings.is_layer_order_circular then
				add({ discriminator = "text", key = "circular", style_rule = sheet.warning, text = "The order of the layers and the presets contradict each other, so the result is only one of several possible ones. Change the order or turn a preset off.", live_region_politeness = "alert" })
			end

			add({ discriminator = "heading", key = "values heading", style_rule = sheet.heading, text = title })
			local effective_lines = settings_overview.list_effective_settings_lines(settings_editor, subject, dependencies.are_dark_colors_shown())
			if #effective_lines == 0 then add_note("no values", "All settings have their default values.") end
			for _, effective_line in ipairs(effective_lines) do
				local layer_table, label = effective_line.line_layer_table, effective_line.line_label
				local can_change = settings_editor.can_change_layer(layer_table.settings_layer, subject)
				local line_children = { { discriminator = "text", key = "value", style_rule = sheet.label, text = label .. ": " .. settings_overview.format_setting_value(effective_line.line_value) } } --: is(line_children, List(things.PageElement))
				if can_change then
					local is_table_for_color_scheme = describe_table(layer_table) ~= describe(layer_table.settings_layer)
					line_children[#line_children + 1] = create_layer_choice("layer", "Layer of " .. label, settings_overview.list_layers_to_choose(settings_editor, subject, effective_line.line_settings_group),
						key_of_layer(layer_table.settings_layer) .. (is_table_for_color_scheme and "+color scheme" or ""), describe_table(layer_table), function(target_layer)
							if not change(subject, settings_overview.create_line_move(effective_line, target_layer), "", "set “" .. label .. "” for “" .. describe(target_layer) .. "”") then return end
							-- Otherwise it would look as if the value was lost.
							for _, line in ipairs(settings_overview.list_effective_settings_lines(settings_editor, subject, dependencies.are_dark_colors_shown())) do
								if line.line_label == label and key_of_layer(line.line_layer_table.settings_layer) ~= key_of_layer(target_layer) then
									message = "“" .. label .. "” is now set for “" .. describe(target_layer) .. "”, but “" .. describe_table(line.line_layer_table) .. "” sets it too and counts more."
								end
							end
						end)
					line_children[#line_children + 1] = { discriminator = "button", key = "remove", style_rule = sheet.action, text = "Remove setting", accessible_name = "Remove the setting " .. label .. " from " .. describe_table(layer_table), press = function()
						change(subject, settings_overview.create_line_removal(effective_line), "", "remove “" .. label .. "” from “" .. describe_table(layer_table) .. "”")
					end }
				else line_children[2] = { discriminator = "text", key = "layer", style_rule = sheet.layer, text = describe_table(layer_table) } end
				if #effective_line.outranked_layer_tables > 0 then
					local outranked_texts = {} --: is(outranked_texts, List(String))
					for i, outranked in ipairs(effective_line.outranked_layer_tables) do
						local outranked_value = declared.find_value(outranked.layer_table_fields, effective_line.effective_line_names)
						outranked_texts[i] = describe_table(outranked) .. (outranked_value ~= nil and " (" .. settings_overview.format_setting_value(outranked_value) .. ")" or "")
					end
					line_children[#line_children + 1] = { discriminator = "text", key = "outranked", style_rule = sheet.outranked, text = "Counts more than: " .. table.concat(outranked_texts, ", ") }
				end
				add({ discriminator = "group", key = effective_line.line_key, style_rule = sheet.line, children = line_children })
			end

			add({ discriminator = "heading", key = "presets heading", style_rule = sheet.heading, text = "Presets" })
			local can_change_for_everything = false
			for _, settings_document_id in ipairs(settings_editor.list_changeable_document_ids(subject)) do can_change_for_everything = can_change_for_everything or settings_document_id == cascades.SETTINGS_FOR_EVERYTHING_ID end
			local layers_for_presets = settings_overview.list_layers_to_choose(settings_editor, subject, nil)
			local usual_layer = nil --: is(usual_layer, Optional(cascades.SettingsLayer))
			for _, settings_layer in ipairs(layers_for_presets) do if not settings_layer.thing_kind and settings_layer.settings_document_id ~= cascades.SETTINGS_OF_TAB_ID then usual_layer = settings_layer end end
			local presets = settings_overview.list_presets(settings_editor, subject)
			if #presets == 0 then add_note("no presets", "There are no presets yet. A preset is a group of settings that are turned on and off together.") end
			for _, preset in ipairs(presets) do
				local preset_name, enabling_layer = preset.listed_preset_name, preset.enabling_layer
				local function switch(target_layer)
					--: is(target_layer, Optional(cascades.SettingsLayer))
					--: returns()
					local document_changes, error_message = settings_overview.create_preset_switch(settings_editor, subject, preset_name, target_layer)
					change(subject, document_changes, error_message, "turn " .. (target_layer and "on" or "off") .. " the preset “" .. preset_name .. "”")
				end
				local preset_children = { { discriminator = "check", key = "on", style_rule = sheet.label, text = "Preset “" .. preset_name .. "”", checked_state = enabling_layer and "true" or "false", set_checked = function(is_checked) switch(is_checked and usual_layer or nil) end } } --: is(preset_children, List(things.PageElement))
				if enabling_layer then preset_children[2] = create_layer_choice("layer", "Where " .. preset_name .. " is turned on", layers_for_presets, key_of_layer(enabling_layer), describe(enabling_layer), switch) end
				if can_change_for_everything then
					preset_children[#preset_children + 1] = { discriminator = "button", key = "delete", style_rule = sheet.action, text = "Delete preset", accessible_name = "Delete the preset " .. preset_name, press = function()
						change(subject, settings_overview.create_preset_deletion(settings_editor, subject, preset_name), "", "delete the preset “" .. preset_name .. "”")
					end }
				end
				add({ discriminator = "group", key = "preset " .. preset_name, style_rule = enabling_layer and sheet.line or sheet.one_row_line, children = preset_children })
			end
			if can_change_for_everything then
				local function create_preset()
					--: returns()
					local preset_name = (new_preset_name_field:get_text():gsub("^%s+", ""):gsub("%s+$", ""))
					local document_changes, error_message = settings_overview.create_preset(settings_editor, subject, preset_name)
					if change(subject, document_changes, error_message, "create the preset “" .. preset_name .. "”") then
						new_preset_name_field:update_text("")
						message = "Turn the preset “" .. preset_name .. "” on, and choose it for the settings above that belong to it."
					end
				end
				add({ discriminator = "group", key = "new preset", style_rule = sheet.new_preset, children = {
					{ discriminator = "text", key = "name label", text = "Name of the new preset" },
					{ discriminator = "field", key = "name", style_rule = sheet.preset_name, accessible_name = "Name of the new preset", text_field = new_preset_name_field, on_editing_ended = function(how) if how == "enter" then create_preset() end end },
					{ discriminator = "button", key = "create", text = "Create preset", press = create_preset },
				} })
			end

			add({ discriminator = "heading", key = "order heading", style_rule = sheet.heading, text = "Order of the layers" })
			add_note("about order", "A setting can be set in several of these layers. The first one in this list that sets it counts.")
			for i, layer_kind in ipairs(resolved_settings.layer_order) do
				local label = settings_overview.describe_layer_kind(layer_kind, subject_type_name)
				local function create_move_button(key, text, is_up, is_disabled)
					--: is(key, String); is(text, String); is(is_up, Boolean); is(is_disabled, Boolean)
					--: returns(things.PageElement)
					return { discriminator = "button", key = key, style_rule = sheet.action, text = text, accessible_name = text .. ": " .. label, is_disabled = is_disabled, press = function()
						local document_changes, error_message = settings_overview.create_layer_order_change(settings_editor, subject, layer_kind, is_up)
						change(subject, document_changes, error_message, text_operations.lowercase_ascii(text) .. " “" .. label .. "” in the order of the layers")
					end }
				end
				add({ discriminator = "group", key = "order " .. layer_kind, style_rule = sheet.one_row_line, children = {
					{ discriminator = "text", key = "name", style_rule = sheet.label, text = i .. ". " .. label },
					{ discriminator = "group", key = "move", style_rule = sheet.action, children = { { discriminator = "group", key = "buttons", style_rule = sheet.buttons, children = { create_move_button("up", "Move up", true, i == 1), create_move_button("down", "Move down", false, i == #resolved_settings.layer_order) } } } },
				} })
			end
			local layer_with_order = settings_overview.find_layer_with_layer_order(settings_editor, subject)
			if layer_with_order then
				local ordering_layer = layer_with_order
				local order_children = { { discriminator = "text", key = "where", style_rule = sheet.label, text = "This order is set for “" .. describe(ordering_layer) .. "”." } } --: is(order_children, List(things.PageElement))
				if settings_editor.can_change_layer(ordering_layer, subject) then
					order_children[2] = { discriminator = "button", key = "reset", style_rule = sheet.action, text = "Remove this order of the layers", press = function() change(subject, settings_overview.create_layer_order_removal(ordering_layer), "", "remove the order of the layers from “" .. describe(ordering_layer) .. "”") end }
				end
				add({ discriminator = "group", key = "order origin", style_rule = sheet.line, children = order_children })
			end
			return { title = title, style_sheet = sheet, header_elements = {}, main_element = { discriminator = "group", key = "settings", style_rule = sheet.everything, children = children } }
		end
		on_view_opened({ page = create_page, size = function() return WINDOW_WIDTH_PX, WINDOW_HEIGHT_PX end, close = way.call_immediately, serialize_state = function() return nil end, actions = way.no_actions, check_for_changes = way.do_nothing, is_paper = true })
	end
	local on_demand_options = { control = nil, action = "show_settings_of_item", fits = function() return true end, title = function(name) return "Settings of " .. name end } --: is(on_demand_options, way.AskedFor)
	local settings_viewers = { { id = "file_settings", supported_type_name = "files.file.File", open = open, on_demand_options = on_demand_options }, { id = "folder_settings", supported_type_name = "folders.folder.Folder", open = open, on_demand_options = on_demand_options } } --: is(settings_viewers, List(way.Viewer))
	return settings_viewers
end

return M
