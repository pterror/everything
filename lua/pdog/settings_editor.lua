-- Changes settings that are spread over several settings documents (pdog.settings_cascade). A change goes to the layer that the current value comes from, so that it has an effect at once (docs/settings.md, "Layers").
local cascades = require("pdog.settings_cascade")
local declared = require("data.declared")
local declared_settings = require("pdog.settings_schema")
local json = require("web.json")
local values = require("web.json_validation")

local M = {}

--: local Json = json.Json
--: local Change = declared.Change
--: local Fields = declared.Fields

-- The settings documents that a program or a page has, without that of a tab.
local SettingsDocumentStore = {} --: is_interface(SettingsDocumentStore)
function SettingsDocumentStore.list_settings_documents()
	--: returns(List(cascades.SettingsDocument))
end
function SettingsDocumentStore.can_change_settings_document(settings_document_id)
	--: is(settings_document_id, String)
	--: returns(Boolean)
end
-- All of the changes or none are made. Returns why they can't be, or nil.
function SettingsDocumentStore.change_settings_document(settings_document_id, changes)
	--: is(settings_document_id, String); is(changes, List(Change))
	--: returns(Optional(String))
end
-- Settings that were changed by other programs are read again.
function SettingsDocumentStore.refresh_settings_documents()
	--: returns()
end

-- The settings of one tab, which are kept with its window.
local TabSettingsStore = {} --: is_interface(TabSettingsStore)
function TabSettingsStore.read_tab_settings()
	--: returns(Fields)
end
function TabSettingsStore.write_tab_settings(new_tab_settings)
	--: is(new_tab_settings, Fields)
	--: returns()
end

-- What a window shows, and its tab. tab_settings_store: nil: it has no settings of its own.
--: SettingsSubject = { subject_type_name = Optional(String), address_key = Optional(String), tab_settings_store = Optional(TabSettingsStore) }
--: extends(SettingsSubject, cascades.SettingsContext)
-- stored_setting_names: in the stored document, where a preset is in the table `presets`.
--: SettingsDocumentPosition = { settings_document_id = String, stored_setting_names = List(String) }
--: extends(SettingsDocumentPosition, cascades.SettingsDocumentReference); extends(SettingsDocumentChange, SettingsDocumentPosition); extends(SettingsDocumentChangePart, SettingsDocumentPosition)
--: SettingsDocumentChange = { settings_document_id = String, stored_setting_names = List(String), new_setting_value = Optional(Json) }
--: SettingsDocumentChangePart = { settings_document_id = String, stored_setting_names = List(String), setting_value_before = Optional(Json), setting_value_after = Optional(Json) }
-- A change that was made. undo_settings_change, redo_settings_change: return why it isn't possible, or nil. serialize_settings_change: gets the change's label.
-- changed_layer_description: the changed layer, if a person might not expect that it's the one that was changed. A preset always has one.
--: SettingsChangeStep = { changed_layer_description = Optional(String), undo_settings_change = Function({}, { Optional(String) }), redo_settings_change = Function({}, { Optional(String) }), serialize_settings_change = Function({ String }, { Json }) }
-- A table with settings in a layer. table_names: where it is in the layer's document. settings_group: "document": the whole document; "thing": what by_type and by_path have; "appearance": a table of `appearance`.
--: SettingsGroup = OneOf("document", "thing", "appearance")
--: SettingsLayerTable = { settings_layer = cascades.SettingsLayer, table_names = List(String), layer_table_fields = Fields }
-- usual_thing_kind: what the change is for if nothing is set yet. nil: everything. is_kept_to_thing: a value that comes from a layer that counts less isn't changed there, but set for the thing.
--: SettingsChangeOptions = { settings_subject = SettingsSubject, settings_group = SettingsGroup, usual_thing_kind = Optional(OneOf("type", "path")), is_kept_to_thing = Boolean, is_dark_appearance = Boolean }
-- resolve_settings_after_changes: as resolve_settings would be after the changes, which aren't made.
--: SettingsEditor = {
--:   resolve_settings = Function({ SettingsSubject }, { cascades.ResolvedSettingsCascade }),
--:   resolve_settings_after_changes = Function({ List(SettingsDocumentChange), SettingsSubject }, { cascades.ResolvedSettingsCascade }),
--:   list_layer_tables = Function({ SettingsSubject, SettingsGroup, Boolean }, { List(SettingsLayerTable) }),
--:   read_settings_of_thing = Function({ SettingsSubject }, { declared_settings.SettingsOfThing }),
--:   find_value_origins = Function({ List(SettingsLayerTable), SettingsGroup }, { Map(String, declared.ValueOrigin) }),
--:   can_change_layer = Function({ cascades.SettingsLayer, SettingsSubject }, { Boolean }),
--:   choose_layer_table_to_change = Function({ List(List(String)), SettingsChangeOptions }, { Optional(SettingsLayerTable), String }),
--:   change_layer_table = Function({ SettingsLayerTable, List(Change), SettingsSubject, Optional(String) }, { Optional(SettingsChangeStep), String }),
--:   change_documents = Function({ List(SettingsDocumentChange), SettingsSubject, Optional(String) }, { Optional(SettingsChangeStep), String }),
--:   read_settings_document = Function({ String, SettingsSubject }, { Fields }),
--:   list_changeable_document_ids = Function({ SettingsSubject }, { List(String) }),
--:   step_from_saved = Function({ Json, SettingsSubject }, { Optional(SettingsChangeStep) }),
--: }

-- show_changed_layer(layer_description): tells the person which layer their change went to.
--: ShowChangedLayerDependency = { show_changed_layer = Function({ String }, {}) }
--: is_data_type(ShowChangedLayerDependency)
--: SettingsEditorDependency = { settings_editor = SettingsEditor }
--: is_data_type(SettingsEditorDependency)

local function join_names(names, more_names)
	--: is(names, List(String)); is(more_names, List(String))
	--: returns(List(String))
	local joined = {} --: is(joined, List(String))
	for _, name in ipairs(names) do joined[#joined + 1] = name end
	for _, name in ipairs(more_names) do joined[#joined + 1] = name end
	return joined
end
M.join_names = join_names

local function begins_with_names(names, first_names)
	--: is(names, List(String)); is(first_names, List(String))
	--: returns(Boolean)
	for i, name in ipairs(first_names) do if names[i] ~= name then return false end end
	return true
end

function M.describe_preset(preset_name)
	--: is(preset_name, String)
	--: returns(String)
	return "Preset “" .. preset_name .. "”"
end
-- What a person calls the layer. type_name: of the subject.
function M.describe_settings_layer(settings_layer, type_name)
	--: is(settings_layer, cascades.SettingsLayer); is(type_name, Optional(String))
	--: returns(String)
	local preset_name = cascades.preset_name_from_layer_kind(settings_layer.settings_document_id)
	local thing_text = settings_layer.thing_kind == "type" and "this type of file" or settings_layer.thing_kind == "path" and (type_name == "folder" and "this folder" or "this file") or nil
	local document_text = preset_name and M.describe_preset(preset_name) or settings_layer.settings_document_id == cascades.SETTINGS_OF_TAB_ID and "This tab" or settings_layer.settings_document_id == cascades.SETTINGS_OF_DEVICE_ID and "This device" or nil
	if document_text and thing_text then return document_text .. ", only " .. thing_text end
	if thing_text then return (thing_text:gsub("^t", "T")) end
	return document_text or "Everywhere"
end

-- nil: it isn't the layer of a preset.
function M.describe_changed_preset(settings_layer, type_name)
	--: is(settings_layer, cascades.SettingsLayer); is(type_name, Optional(String))
	--: returns(Optional(String))
	return cascades.preset_name_from_layer_kind(settings_layer.settings_document_id) and M.describe_settings_layer(settings_layer, type_name) or nil
end

-- What is undone and redone: whole tables where they weren't there before or are gone afterwards, so that no empty ones are left behind.
local function list_change_parts(before, after, settings_document_id, changes)
	--: is(before, Fields); is(after, Fields); is(settings_document_id, String); is(changes, List(SettingsDocumentChange))
	--: returns(List(SettingsDocumentChangePart))
	local parts = {} --: is(parts, List(SettingsDocumentChangePart))
	for _, change in ipairs(changes) do
		if change.settings_document_id == settings_document_id then
			local names = {} --: is(names, List(String))
			for _, name in ipairs(change.stored_setting_names) do
				names[#names + 1] = name
				if (declared.find_value(before, names) == nil) ~= (declared.find_value(after, names) == nil) then break end
			end
			local is_included = false
			for _, part in ipairs(parts) do is_included = is_included or begins_with_names(names, part.stored_setting_names) end
			if not is_included then parts[#parts + 1] = { settings_document_id = settings_document_id, stored_setting_names = names, setting_value_before = declared.find_value(before, names), setting_value_after = declared.find_value(after, names) } end
		end
	end
	return parts
end

-- The settings of no thing in particular. Also returns the layers that they are from, the one that counts least first, and where each value that is set comes from: layer_index is that in this list.
function M.read_effective_settings(documents)
	--: is(documents, List(cascades.SettingsDocument))
	--: returns(declared_settings.Settings, List(cascades.SettingsLayer), Map(String, declared.ValueOrigin))
	local layers, value_origins = {}, {} --: is(layers, List(Fields)); is(value_origins, Map(String, declared.ValueOrigin))
	local root_layers = cascades.resolve_settings_cascade(documents, { subject_type_name = nil, address_key = nil }).settings_layers
	for i, settings_layer in ipairs(root_layers) do layers[i] = settings_layer.document_fields end
	return declared.read(declared_settings.read, layers, {}, nil, nil, value_origins), root_layers, value_origins
end

-- The settings documents that a program or a page has.
--: SettingsEditorDependencies = { settings_document_store = SettingsDocumentStore }
--: is_data_type(SettingsEditorDependencies)

function M.create_settings_editor(dependencies)
	--: is(dependencies, SettingsEditorDependencies)
	--: returns(SettingsEditor)
	local settings_document_store = dependencies.settings_document_store
	local function list_documents(subject)
		--: is(subject, SettingsSubject)
		--: returns(List(cascades.SettingsDocument))
		local documents, tab_settings_store = {}, subject.tab_settings_store --: is(documents, List(cascades.SettingsDocument))
		for _, document in ipairs(settings_document_store.list_settings_documents()) do documents[#documents + 1] = document end
		if tab_settings_store then documents[#documents + 1] = { settings_document_id = cascades.SETTINGS_OF_TAB_ID, document_fields = tab_settings_store.read_tab_settings() } end
		return documents
	end
	local function read_document(settings_document_id, subject)
		--: is(settings_document_id, String); is(subject, SettingsSubject)
		--: returns(Fields)
		local document = cascades.find_settings_document(list_documents(subject), settings_document_id)
		return document and document.document_fields or {}
	end
	local function resolve_settings(subject)
		--: is(subject, SettingsSubject)
		--: returns(cascades.ResolvedSettingsCascade)
		return cascades.resolve_settings_cascade(list_documents(subject), { subject_type_name = subject.subject_type_name, address_key = subject.address_key })
	end
	-- The one that counts least first. Those for the dark or light color scheme count more than the rest of their layer.
	local function list_layer_tables(subject, settings_group, is_dark)
		--: is(subject, SettingsSubject); is(settings_group, SettingsGroup); is(is_dark, Boolean)
		--: returns(List(SettingsLayerTable))
		local layer_tables = {} --: is(layer_tables, List(SettingsLayerTable))
		for _, settings_layer in ipairs(resolve_settings(subject).settings_layers) do
			local function add_table(table_names)
				--: is(table_names, List(String))
				--: returns()
				layer_tables[#layer_tables + 1] = { settings_layer = settings_layer, table_names = table_names, layer_table_fields = declared.fields_at(settings_layer.document_fields, table_names) }
			end
			if settings_group == "appearance" then
				add_table(settings_layer.appearance_table_names)
				if not settings_layer.thing_kind then add_table({ "appearance", is_dark and "dark" or "light" }) end
			elseif settings_group == "thing" or not settings_layer.thing_kind then add_table(settings_layer.general_table_names) end
		end
		return layer_tables
	end
	local function find_value_origins(layer_tables, settings_group)
		--: is(layer_tables, List(SettingsLayerTable)); is(settings_group, SettingsGroup)
		--: returns(Map(String, declared.ValueOrigin))
		local layers, value_origins = {}, {} --: is(layers, List(Fields)); is(value_origins, Map(String, declared.ValueOrigin))
		for i, layer_table in ipairs(layer_tables) do layers[i] = layer_table.layer_table_fields end
		if settings_group == "appearance" then declared.read(declared_settings.read_layer, layers, {}, nil, nil, value_origins)
		elseif settings_group == "thing" then declared.read(declared_settings.read_settings_of_thing, layers, {}, nil, nil, value_origins)
		else declared.read(declared_settings.read, layers, {}, nil, nil, value_origins) end
		return value_origins
	end
	local function read_settings_of_thing(subject)
		--: is(subject, SettingsSubject)
		--: returns(declared_settings.SettingsOfThing)
		local layers = {} --: is(layers, List(Fields))
		for i, layer_table in ipairs(list_layer_tables(subject, "thing", false)) do layers[i] = layer_table.layer_table_fields end
		return declared.read(declared_settings.read_settings_of_thing, layers, {}, nil, nil)
	end
	local function can_change_stored_document(settings_document_id, subject)
		--: is(settings_document_id, String); is(subject, SettingsSubject)
		--: returns(Boolean)
		if settings_document_id == cascades.SETTINGS_OF_TAB_ID then return subject.tab_settings_store ~= nil end
		return settings_document_store.can_change_settings_document(settings_document_id)
	end
	local function can_change_layer(settings_layer, subject)
		--: is(settings_layer, cascades.SettingsLayer); is(subject, SettingsSubject)
		--: returns(Boolean)
		return can_change_stored_document(cascades.stored_document_from_id(settings_layer.settings_document_id), subject)
	end

	-- names_of_settings: from the table on.
	local function choose_layer_table_to_change(names_of_settings, options)
		--: is(names_of_settings, List(List(String))); is(options, SettingsChangeOptions)
		--: returns(Optional(SettingsLayerTable), String)
		local subject = options.settings_subject
		local layer_tables = list_layer_tables(subject, options.settings_group, options.is_dark_appearance)
		local value_origins, origin_index, usual_index, own_index = find_value_origins(layer_tables, options.settings_group), 0, 0, 0
		for _, names in ipairs(names_of_settings) do
			local value_origin = value_origins[declared.path(names)]
			if value_origin and value_origin.layer_index > origin_index then origin_index = value_origin.layer_index end
			for i, layer_table in ipairs(layer_tables) do if declared.find_value(layer_table.layer_table_fields, names) ~= nil and i > origin_index then origin_index = i end end
		end
		for i, layer_table in ipairs(layer_tables) do
			local settings_layer = layer_table.settings_layer
			if settings_layer.thing_kind == options.usual_thing_kind and layer_table.table_names[2] ~= "dark" and layer_table.table_names[2] ~= "light" then
				if settings_layer.settings_document_id == cascades.SETTINGS_FOR_EVERYTHING_ID then usual_index = i elseif settings_layer.settings_document_id == cascades.SETTINGS_OF_DEVICE_ID then own_index = i end
			end
		end
		local index = origin_index > 0 and origin_index or usual_index
		if options.is_kept_to_thing and index < usual_index then index = usual_index end
		local chosen_table = layer_tables[index]
		if chosen_table and can_change_layer(chosen_table.settings_layer, subject) then return chosen_table, "" end
		-- A device that can't change that layer has one of its own.
		local own_table = layer_tables[own_index]
		if not own_table or not can_change_layer(own_table.settings_layer, subject) then return nil, "These settings can't be changed here." end
		if chosen_table and origin_index > own_index then return nil, "“" .. M.describe_settings_layer(chosen_table.settings_layer, subject.subject_type_name) .. "” sets this and counts more than what this device can change." end
		return own_table, ""
	end

	local function write_parts(parts, is_after, subject)
		--: is(parts, List(SettingsDocumentChangePart)); is(is_after, Boolean); is(subject, SettingsSubject)
		--: returns(Optional(String))
		local document_ids, is_listed = {}, {} --: is(document_ids, List(String)); is(is_listed, Set(String))
		for _, part in ipairs(parts) do
			if not is_listed[part.settings_document_id] then document_ids[#document_ids + 1] = part.settings_document_id end
			is_listed[part.settings_document_id] = true
		end
		for i, settings_document_id in ipairs(document_ids) do
			local changes, tab_settings_store, error_message = {}, subject.tab_settings_store, nil --: is(changes, List(Change)); is(error_message, Optional(String))
			for _, part in ipairs(parts) do
				local value = part.setting_value_before
				if is_after then value = part.setting_value_after end
				if part.settings_document_id == settings_document_id then changes[#changes + 1] = { names = part.stored_setting_names, value = value } end
			end
			if settings_document_id ~= cascades.SETTINGS_OF_TAB_ID then error_message = settings_document_store.change_settings_document(settings_document_id, changes)
			elseif tab_settings_store then tab_settings_store.write_tab_settings(declared.apply_changes(tab_settings_store.read_tab_settings(), changes))
			else error_message = "The tab with these settings is closed." end
			if error_message then
				local made_parts = {} --: is(made_parts, List(SettingsDocumentChangePart))
				for _, part in ipairs(parts) do for j = 1, i - 1 do if document_ids[j] == part.settings_document_id then made_parts[#made_parts + 1] = part end end end
				if #made_parts > 0 then write_parts(made_parts, not is_after, subject) end
				return error_message
			end
		end
		return nil
	end
	local function create_step(parts, subject, changed_layer_description)
		--: is(parts, List(SettingsDocumentChangePart)); is(subject, SettingsSubject); is(changed_layer_description, Optional(String))
		--: returns(SettingsChangeStep)
		return { changed_layer_description = changed_layer_description, undo_settings_change = function() return write_parts(parts, false, subject) end, redo_settings_change = function() return write_parts(parts, true, subject) end, serialize_settings_change = function(text)
			--: is(text, String)
			local items = {} --: is(items, List(Json))
			for i, part in ipairs(parts) do
				local names, fields = {}, {} --: is(names, List(Json)); is(fields, Fields)
				for j, name in ipairs(part.stored_setting_names) do names[j] = name end
				fields.names, fields.before, fields.after = { discriminator = "list", items = names }, part.setting_value_before, part.setting_value_after
				if part.settings_document_id ~= cascades.SETTINGS_FOR_EVERYTHING_ID then fields.settings_document_id = part.settings_document_id end
				items[i] = { discriminator = "object", fields = fields }
			end
			local saved_fields = { is = "settings", text = text, parts = { discriminator = "list", items = items } } --: is(saved_fields, Fields)
			return { discriminator = "object", fields = saved_fields }
		end }
	end
	local function change_documents(changes, subject, changed_layer_description)
		--: is(changes, List(SettingsDocumentChange)); is(subject, SettingsSubject); is(changed_layer_description, Optional(String))
		--: returns(Optional(SettingsChangeStep), String)
		settings_document_store.refresh_settings_documents()
		local parts = {} --: is(parts, List(SettingsDocumentChangePart))
		for _, document in ipairs(list_documents(subject)) do
			local own_changes = {} --: is(own_changes, List(Change))
			for _, change in ipairs(changes) do if change.settings_document_id == document.settings_document_id then own_changes[#own_changes + 1] = { names = change.stored_setting_names, value = change.new_setting_value } end end
			if #own_changes > 0 then for _, part in ipairs(list_change_parts(document.document_fields, declared.apply_changes(document.document_fields, own_changes), document.settings_document_id, changes)) do parts[#parts + 1] = part end end
		end
		local step = create_step(parts, subject, changed_layer_description)
		local error_message = step.redo_settings_change()
		if error_message then return nil, error_message end
		return step, ""
	end
	local function resolve_settings_after_changes(document_changes, subject)
		--: is(document_changes, List(SettingsDocumentChange)); is(subject, SettingsSubject)
		--: returns(cascades.ResolvedSettingsCascade)
		local documents = {} --: is(documents, List(cascades.SettingsDocument))
		for i, document in ipairs(list_documents(subject)) do
			local own_changes = {} --: is(own_changes, List(Change))
			for _, change in ipairs(document_changes) do if change.settings_document_id == document.settings_document_id then own_changes[#own_changes + 1] = { names = change.stored_setting_names, value = change.new_setting_value } end end
			documents[i] = { settings_document_id = document.settings_document_id, document_fields = declared.apply_changes(document.document_fields, own_changes) }
		end
		return cascades.resolve_settings_cascade(documents, { subject_type_name = subject.subject_type_name, address_key = subject.address_key })
	end
	return { resolve_settings_after_changes = resolve_settings_after_changes, resolve_settings = resolve_settings, list_layer_tables = list_layer_tables, read_settings_of_thing = read_settings_of_thing, find_value_origins = find_value_origins, can_change_layer = can_change_layer, choose_layer_table_to_change = choose_layer_table_to_change, read_settings_document = read_document, change_documents = change_documents,
		change_layer_table = function(layer_table, changes, subject, changed_layer_description)
			local settings_document_id, first_names = cascades.stored_document_from_id(layer_table.settings_layer.settings_document_id)
			local document_changes = {} --: is(document_changes, List(SettingsDocumentChange))
			for i, change in ipairs(changes) do document_changes[i] = { settings_document_id = settings_document_id, stored_setting_names = join_names(join_names(first_names, layer_table.table_names), change.names), new_setting_value = change.value } end
			return change_documents(document_changes, subject, changed_layer_description or M.describe_changed_preset(layer_table.settings_layer, subject.subject_type_name))
		end, list_changeable_document_ids = function(subject)
			local document_ids = {} --: is(document_ids, List(String))
			for _, document in ipairs(list_documents(subject)) do if can_change_stored_document(document.settings_document_id, subject) then document_ids[#document_ids + 1] = document.settings_document_id end end
			return document_ids
		end, step_from_saved = function(saved_step, subject)
			local is_valid, step = pcall(function()
				local saved_fields = values.expect_fields(saved_step)
				if values.expect_text(saved_fields.is) ~= "settings" then return nil end
				local parts = {} --: is(parts, List(SettingsDocumentChangePart))
				for i, saved_part in ipairs(values.expect_items(saved_fields.parts)) do
					local part_fields, names = values.expect_fields(saved_part), {} --: is(names, List(String))
					for j, name in ipairs(values.expect_items(part_fields.names)) do names[j] = values.expect_text(name) end
					local settings_document_id = part_fields.settings_document_id
					parts[i] = { settings_document_id = type(settings_document_id) == "string" and settings_document_id or cascades.SETTINGS_FOR_EVERYTHING_ID, stored_setting_names = names, setting_value_before = part_fields.before, setting_value_after = part_fields.after }
				end
				return create_step(parts, subject, nil)
			end)
			return is_valid and step or nil
		end }
end

M.SettingsDocumentStore, M.TabSettingsStore = SettingsDocumentStore, TabSettingsStore

return M
