-- Which settings are set for a thing, by which layer, and the changes that a person makes there: removing a value, moving it to another layer, presets and the order of the layers (docs/settings.md, "Layers").
-- Each change is a list for SettingsEditor.change_documents, or nil and why it isn't possible.
local cascades = require("pdog.settings_cascade")
local declared = require("data.declared")
local json = require("web.json")
local settings_editors = require("pdog.settings_editor")
local text_operations = require("unicode.text_operations")

local M = {}

--: local Json = json.Json
--: local SettingsSubject = settings_editors.SettingsSubject
-- effective_line_names: of the line that has the value, from the layer's table on. line_key: unique in the overview, and the same while the line is in this layer.
-- outranked_layer_tables: those that set the same line and count less, the one that counts most first.
--: EffectiveSettingsLine = { line_key = String, line_label = String, line_value = Json, effective_line_names = List(String), line_settings_group = settings_editors.SettingsGroup, line_layer_table = settings_editors.SettingsLayerTable, outranked_layer_tables = List(settings_editors.SettingsLayerTable) }
-- enabling_layer: the one that counts most. nil: the preset is off.
--: PresetState = { listed_preset_name = String, enabling_layer = Optional(cascades.SettingsLayer) }
--: SettingsDocumentChanges = List(settings_editors.SettingsDocumentChange)

-- Shown in parts of their own, or where they apply.
local IS_LEFT_OUT = { appearance = true, by_path = true, by_type = true, disabled_presets = true, enabled_presets = true, layer_order = true, presets = true } --: is(IS_LEFT_OUT, Set(String))

-- Such as "Opacity › Window" for appearance.default.opacity.window.
local function label_from_line_names(line_names)
	--: is(line_names, List(String))
	--: returns(String)
	local words = {} --: is(words, List(String))
	for i, name in ipairs(line_names) do
		local text = (name:gsub("_", " "))
		local first_letter, other_letters = text:match("^(%l)(.*)$")
		words[i] = first_letter and other_letters and text_operations.uppercase_ascii(first_letter) .. other_letters or text
	end
	return table.concat(words, " › ")
end

function M.format_setting_value(value)
	--: is(value, Json)
	--: returns(String)
	if value == true then return "on" elseif value == false then return "off" elseif type(value) == "string" then return value == "" and "“”" or value end
	if type(value) == "table" and value.discriminator == "list" then
		local texts = {} --: is(texts, List(String))
		for i, item in ipairs(value.items) do texts[i] = M.format_setting_value(item) end
		return #texts == 0 and "none" or table.concat(texts, ", ")
	end
	return json.serialize_surrogateescape(value)
end

function M.list_effective_settings_lines(settings_editor, subject, is_dark)
	--: is(settings_editor, settings_editors.SettingsEditor); is(subject, SettingsSubject); is(is_dark, Boolean)
	--: returns(List(EffectiveSettingsLine))
	local lines, is_listed = {}, {} --: is(lines, List(EffectiveSettingsLine)); is(is_listed, Set(String))
	for _, settings_group in ipairs({ "appearance", "thing", "document" }) do
		--: is(settings_group, settings_editors.SettingsGroup)
		local layer_tables = settings_editor.list_layer_tables(subject, settings_group, is_dark)
		for _, value_origin in pairs(settings_editor.find_value_origins(layer_tables, settings_group)) do
			local layer_table, line_names = layer_tables[value_origin.layer_index], value_origin.line_names
			local value = layer_table and declared.find_value(layer_table.layer_table_fields, line_names)
			if layer_table and value ~= nil and (settings_group == "appearance" or not IS_LEFT_OUT[line_names[1] or ""]) then
				local group_key = settings_group == "appearance" and "appearance" or "general"
				local line_key = group_key .. "\0" .. declared.path(line_names) .. "\0" .. table.concat(layer_table.settings_layer.layer_kinds, "+") .. "\0" .. table.concat(layer_table.table_names, "\0")
				if not is_listed[line_key] then
					local outranked_layer_tables = {} --: is(outranked_layer_tables, List(settings_editors.SettingsLayerTable))
					for i = value_origin.layer_index - 1, 1, -1 do
						local outranked = layer_tables[i]
						if outranked and declared.find_value(outranked.layer_table_fields, line_names) ~= nil then outranked_layer_tables[#outranked_layer_tables + 1] = outranked end
					end
					lines[#lines + 1] = { line_key = line_key, line_label = label_from_line_names(line_names), line_value = value, effective_line_names = line_names, line_settings_group = settings_group, line_layer_table = layer_table, outranked_layer_tables = outranked_layer_tables }
				end
				is_listed[line_key] = true
			end
		end
	end
	table.sort(lines, function(line, other_line)
		if line.line_label ~= other_line.line_label then return line.line_label < other_line.line_label end
		return line.line_key < other_line.line_key
	end)
	return lines
end

-- Those that a person can move a setting to or turn a preset on in, the one that counts most first. settings_group: nil: for a preset.
function M.list_layers_to_choose(settings_editor, subject, settings_group)
	--: is(settings_editor, settings_editors.SettingsEditor); is(subject, SettingsSubject); is(settings_group, Optional(settings_editors.SettingsGroup))
	--: returns(List(cascades.SettingsLayer))
	local all_layers, layers, can_change_for_everything = settings_editor.resolve_settings(subject).settings_layers, {}, false --: is(layers, List(cascades.SettingsLayer))
	for _, settings_layer in ipairs(all_layers) do if settings_layer.settings_document_id == cascades.SETTINGS_FOR_EVERYTHING_ID then can_change_for_everything = settings_editor.can_change_layer(settings_layer, subject) end end
	-- Settings for single files and types are usually for all devices. Where a device can't change those, it has its own.
	local document_id_for_things = can_change_for_everything and cascades.SETTINGS_FOR_EVERYTHING_ID or cascades.SETTINGS_OF_DEVICE_ID
	for i = #all_layers, 1, -1 do
		local settings_layer = all_layers[i]
		if not settings_layer then break end
		local is_offered = not settings_layer.thing_kind or settings_layer.settings_document_id == document_id_for_things and settings_group ~= "document"
		-- Only settings of what the tab shows can differ between tabs.
		if settings_group == "document" and settings_layer.settings_document_id == cascades.SETTINGS_OF_TAB_ID then is_offered = false end
		if not settings_group and cascades.preset_name_from_layer_kind(settings_layer.settings_document_id) then is_offered = false end
		if is_offered and settings_editor.can_change_layer(settings_layer, subject) then layers[#layers + 1] = settings_layer end
	end
	return layers
end

local function create_layer_change(settings_layer, table_names, line_names, new_setting_value)
	--: is(settings_layer, cascades.SettingsLayer); is(table_names, List(String)); is(line_names, List(String)); is(new_setting_value, Optional(Json))
	--: returns(settings_editors.SettingsDocumentChange)
	local settings_document_id, first_names = cascades.stored_document_from_id(settings_layer.settings_document_id)
	return { settings_document_id = settings_document_id, stored_setting_names = settings_editors.join_names(settings_editors.join_names(first_names, table_names), line_names), new_setting_value = new_setting_value }
end
local function create_text_list(texts)
	--: is(texts, List(String))
	--: returns(Optional(Json))
	local items = {} --: is(items, List(Json))
	for i, text in ipairs(texts) do items[i] = text end
	return #items > 0 and { discriminator = "list", items = items } or nil
end
local function read_general_texts(settings_layer, setting_name)
	--: is(settings_layer, cascades.SettingsLayer); is(setting_name, String)
	--: returns(List(String))
	return cascades.read_texts(declared.find_value(settings_layer.document_fields, settings_editors.join_names(settings_layer.general_table_names, { setting_name })))
end
local function without_text(texts, removed_text)
	--: is(texts, List(String)); is(removed_text, String)
	--: returns(List(String), Boolean)
	local other_texts = {} --: is(other_texts, List(String))
	for _, text in ipairs(texts) do if text ~= removed_text then other_texts[#other_texts + 1] = text end end
	return other_texts, #other_texts < #texts
end

function M.create_line_removal(effective_line)
	--: is(effective_line, EffectiveSettingsLine)
	--: returns(SettingsDocumentChanges)
	return { create_layer_change(effective_line.line_layer_table.settings_layer, effective_line.line_layer_table.table_names, effective_line.effective_line_names, nil) }
end
function M.create_line_move(effective_line, target_layer)
	--: is(effective_line, EffectiveSettingsLine); is(target_layer, cascades.SettingsLayer)
	--: returns(SettingsDocumentChanges)
	local changes = M.create_line_removal(effective_line)
	changes[#changes + 1] = create_layer_change(target_layer, effective_line.line_settings_group == "appearance" and target_layer.appearance_table_names or target_layer.general_table_names, effective_line.effective_line_names, effective_line.line_value)
	return changes
end

function M.list_presets(settings_editor, subject)
	--: is(settings_editor, settings_editors.SettingsEditor); is(subject, SettingsSubject)
	--: returns(List(PresetState))
	local enabling_layer_by_preset_name, presets = {}, {} --: is(enabling_layer_by_preset_name, Map(String, cascades.SettingsLayer)); is(presets, List(PresetState))
	for _, enabled_preset in ipairs(settings_editor.resolve_settings(subject).enabled_presets) do enabling_layer_by_preset_name[enabled_preset.preset_name] = enabled_preset.enabling_layers[1] end
	for preset_name in pairs(declared.fields_at(settings_editor.read_settings_document(cascades.SETTINGS_FOR_EVERYTHING_ID, subject), { "presets" })) do presets[#presets + 1] = { listed_preset_name = preset_name, enabling_layer = enabling_layer_by_preset_name[preset_name] } end
	table.sort(presets, function(preset, other_preset) return preset.listed_preset_name < other_preset.listed_preset_name end)
	return presets
end

local function is_preset_enabled(resolved_settings, preset_name)
	--: is(resolved_settings, cascades.ResolvedSettingsCascade); is(preset_name, String)
	--: returns(Boolean)
	for _, enabled_preset in ipairs(resolved_settings.enabled_presets) do if enabled_preset.preset_name == preset_name then return true end end
	return false
end
-- All that the layers which can be changed say about the preset.
local function create_preset_mention_removals(settings_editor, subject, preset_name)
	--: is(settings_editor, settings_editors.SettingsEditor); is(subject, SettingsSubject); is(preset_name, String)
	--: returns(SettingsDocumentChanges)
	local changes = {} --: is(changes, SettingsDocumentChanges)
	for _, settings_layer in ipairs(settings_editor.resolve_settings(subject).settings_layers) do
		-- What another preset turns on belongs to that one.
		if settings_editor.can_change_layer(settings_layer, subject) and not cascades.preset_name_from_layer_kind(settings_layer.settings_document_id) then
			for setting_name, mention in pairs({ enabled_presets = preset_name, disabled_presets = preset_name, layer_order = cascades.PRESET_ID_PREFIX .. preset_name }) do
				local other_texts, is_mentioned = without_text(read_general_texts(settings_layer, setting_name), mention)
				if is_mentioned then changes[#changes + 1] = create_layer_change(settings_layer, settings_layer.general_table_names, { setting_name }, create_text_list(other_texts)) end
			end
		end
	end
	return changes
end

-- Right above the target layer, wherever it was before. target_layer: nil: turned off.
function M.create_preset_switch(settings_editor, subject, preset_name, target_layer)
	--: is(settings_editor, settings_editors.SettingsEditor); is(subject, SettingsSubject); is(preset_name, String); is(target_layer, Optional(cascades.SettingsLayer))
	--: returns(Optional(SettingsDocumentChanges), String)
	local changes = create_preset_mention_removals(settings_editor, subject, preset_name)
	local function add_mention(settings_layer, setting_name)
		--: is(settings_layer, cascades.SettingsLayer); is(setting_name, String)
		--: returns()
		local texts = without_text(read_general_texts(settings_layer, setting_name), preset_name)
		texts[#texts + 1] = preset_name
		changes[#changes + 1] = create_layer_change(settings_layer, settings_layer.general_table_names, { setting_name }, create_text_list(texts))
	end
	if target_layer then
		add_mention(target_layer, "enabled_presets")
		if is_preset_enabled(settings_editor.resolve_settings_after_changes(changes, subject), preset_name) then return changes, "" end
		return nil, "A layer that can't be changed here turns this preset off and counts more."
	end
	if not is_preset_enabled(settings_editor.resolve_settings_after_changes(changes, subject), preset_name) then return changes, "" end
	-- Another preset, or a layer that can't be changed here, still turns it on.
	for _, settings_layer in ipairs(M.list_layers_to_choose(settings_editor, subject, nil)) do
		if not settings_layer.thing_kind and settings_layer.settings_document_id ~= cascades.SETTINGS_OF_TAB_ID then
			add_mention(settings_layer, "disabled_presets")
			if not is_preset_enabled(settings_editor.resolve_settings_after_changes(changes, subject), preset_name) then return changes, "" end
			changes[#changes] = nil
		end
	end
	return nil, "A layer that counts more than what can be changed here turns this preset on."
end

function M.create_preset(settings_editor, subject, preset_name)
	--: is(settings_editor, settings_editors.SettingsEditor); is(subject, SettingsSubject); is(preset_name, String)
	--: returns(Optional(SettingsDocumentChanges), String)
	if preset_name == "" then return nil, "Enter a name for the preset." end
	for _, preset in ipairs(M.list_presets(settings_editor, subject)) do if preset.listed_preset_name == preset_name then return nil, "There is already a preset “" .. preset_name .. "”." end end
	local no_fields = {} --: is(no_fields, declared.Fields)
	return { { settings_document_id = cascades.SETTINGS_FOR_EVERYTHING_ID, stored_setting_names = { "presets", preset_name }, new_setting_value = { discriminator = "object", fields = no_fields } } }, ""
end
function M.create_preset_deletion(settings_editor, subject, preset_name)
	--: is(settings_editor, settings_editors.SettingsEditor); is(subject, SettingsSubject); is(preset_name, String)
	--: returns(SettingsDocumentChanges)
	local changes = create_preset_mention_removals(settings_editor, subject, preset_name)
	changes[#changes + 1] = { settings_document_id = cascades.SETTINGS_FOR_EVERYTHING_ID, stored_setting_names = { "presets", preset_name }, new_setting_value = nil }
	return changes
end

-- The layer that the order comes from, or nil if it's the default order.
function M.find_layer_with_layer_order(settings_editor, subject)
	--: is(settings_editor, settings_editors.SettingsEditor); is(subject, SettingsSubject)
	--: returns(Optional(cascades.SettingsLayer))
	local settings_layers = settings_editor.resolve_settings(subject).settings_layers
	for i = #settings_layers, 1, -1 do
		local settings_layer = settings_layers[i]
		if settings_layer and #read_general_texts(settings_layer, "layer_order") > 0 then return settings_layer end
	end
	return nil
end
-- Puts a kind of layer one place up, where it counts more, or down.
function M.create_layer_order_change(settings_editor, subject, layer_kind, is_up)
	--: is(settings_editor, settings_editors.SettingsEditor); is(subject, SettingsSubject); is(layer_kind, String); is(is_up, Boolean)
	--: returns(Optional(SettingsDocumentChanges), String)
	local new_layer_order, index = {}, nil --: is(new_layer_order, List(String)); is(index, Optional(Number))
	local layer_order = settings_editor.resolve_settings(subject).layer_order
	for i, one_kind in ipairs(layer_order) do if one_kind == layer_kind then index = i end end
	local other_index = index and index + (is_up and -1 or 1) or 0
	local other_kind = layer_order[other_index]
	if not index or not other_kind then return nil, "It's already " .. (is_up and "first." or "last.") end
	for i, one_kind in ipairs(layer_order) do new_layer_order[#new_layer_order + 1] = i == index and other_kind or i == other_index and layer_kind or one_kind end
	local target_layer = M.find_layer_with_layer_order(settings_editor, subject)
	if not target_layer or not settings_editor.can_change_layer(target_layer, subject) then
		target_layer = nil
		for _, settings_layer in ipairs(M.list_layers_to_choose(settings_editor, subject, nil)) do
			-- The last one is that for everything, if it can be changed here.
			if not settings_layer.thing_kind and settings_layer.settings_document_id ~= cascades.SETTINGS_OF_TAB_ID then target_layer = settings_layer end
		end
	end
	if not target_layer then return nil, "The order can't be changed here." end
	local changes = { create_layer_change(target_layer, target_layer.general_table_names, { "layer_order" }, create_text_list(new_layer_order)) } --: is(changes, SettingsDocumentChanges)
	local resolved_settings = settings_editor.resolve_settings_after_changes(changes, subject)
	if resolved_settings.is_layer_order_circular then return nil, "With this order, another layer would decide the order, and that one has a different order." end
	if table.concat(resolved_settings.layer_order, "\n") ~= table.concat(new_layer_order, "\n") then return nil, "Another layer that counts more sets the order." end
	return changes, ""
end
-- Back to the default order, or to that of a layer that counts less.
function M.create_layer_order_removal(layer_with_order)
	--: is(layer_with_order, cascades.SettingsLayer)
	--: returns(SettingsDocumentChanges)
	return { create_layer_change(layer_with_order, layer_with_order.general_table_names, { "layer_order" }, nil) }
end

-- Of a layer kind in the order, where "path" is for all documents.
function M.describe_layer_kind(layer_kind, subject_type_name)
	--: is(layer_kind, String); is(subject_type_name, Optional(String))
	--: returns(String)
	local preset_name = cascades.preset_name_from_layer_kind(layer_kind)
	if preset_name then return "Preset “" .. preset_name .. "”" end
	if layer_kind == cascades.SETTINGS_OF_TAB_ID then return "This tab" elseif layer_kind == cascades.SETTINGS_OF_DEVICE_ID then return "This device" elseif layer_kind == "type" then return "This type of file" end
	if layer_kind == "path" then return subject_type_name == "folder" and "This folder" or "This file" end
	return "Everywhere"
end

return M
