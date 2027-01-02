-- What people change of the appearance with actions, and how that is undone. It's the same in windows and in the web page; only the settings documents that can be changed differ (pdog.settings_editor).
--
--   appearance_changes.new({ appearance_layers, settings_editor }) -> AppearanceEditor. Each function gets what the window shows, as a SettingsSubject.
--   AppearanceEditor:
--     change_color_scheme(subject, color_scheme): "dark", "light", or nil for the desktop's. find_chosen_color_scheme(): what is set, or nil
--     change_appearance_of_thing(subject, f) -> a SettingsChangeStep, or nil and why. f(layer) -> data.declared's Changes, made with the settings of the layer that is changed: the one that the current values come from, or else that of this thing. change_appearance_everywhere(subject, f): the same, or else for everything
--     increase_window_transparency(subject, by): changes the transparency of windows where it's set, or else for everything
--     change_text_editor_setting(subject, f): f(settings) -> the Change of a setting of text_editor. It's changed where it's set, or else for everything
--     move_appearance_to_type(subject), move_appearance_to_all(subject): the settings of this thing apply to its type, or to everything
--     arrange_list(subject, kind, arranged): sets the sort, filter and layout of this list, those that aren't nil. kind: the id of its kind (pdog.list_types), which is also the type that its look is asked by
--     arrange_all_lists(subject, kind, what): what "sort", "filter" or "layout" says for this list applies to all lists of its kind, replacing their own settings
--     remove_appearance_of_thing(subject): removes the thing's own settings. has_appearance_of_thing(subject). update_moved_addresses(f) -> why not, or nil. f(address) -> its new address, or nil
--     change_from_saved(saved, subject) -> the SettingsChangeStep
local arranging = require("pdog.list_sorting")
local cascades = require("pdog.settings_cascade")
local declared = require("data.declared")
local declared_settings = require("pdog.settings_schema")
local json = require("web.json")
local look_layers = require("pdog.appearance_layers")
local settings_editors = require("pdog.settings_editor")

local M = {}

--: local Json = json.Json
--: local Change = declared.Change
--: local Fields = declared.Fields
--: local Layer = declared_settings.Layer
--: local SettingsChangeStep = settings_editors.SettingsChangeStep
--: local SettingsSubject = settings_editors.SettingsSubject
--: Options = { appearance_layers = look_layers.AppearanceLayers, settings_editor = settings_editors.SettingsEditor }
--: extends(Options, settings_editors.SettingsEditorDependency)
--: is_data_type(Options)
--: AppearanceEditor = {
--:     change_color_scheme = Function({ SettingsSubject, Optional(String) }, { Optional(SettingsChangeStep), String }),
--:     find_chosen_color_scheme = Function({}, { Optional(String) }),
--:     change_appearance_of_thing = Function({ SettingsSubject, Function({ Layer }, { List(Change) }) }, { Optional(SettingsChangeStep), String }),
--:     change_appearance_everywhere = Function({ SettingsSubject, Function({ Layer }, { List(Change) }) }, { Optional(SettingsChangeStep), String }),
--:     increase_window_transparency = Function({ SettingsSubject, Number }, { Optional(SettingsChangeStep), String }),
--:     change_text_editor_setting = Function({ SettingsSubject, Function({ declared_settings.TextEditor }, { Change }) }, { Optional(SettingsChangeStep), String }),
--:     move_appearance_to_type = Function({ SettingsSubject }, { Optional(SettingsChangeStep), String }),
--:     move_appearance_to_all = Function({ SettingsSubject }, { Optional(SettingsChangeStep), String }),
--:     arrange_list = Function({ SettingsSubject, String, arranging.Arranged }, { Optional(SettingsChangeStep), String }),
--:     arrange_all_lists = Function({ SettingsSubject, String, OneOf("sort", "filter", "layout") }, { Optional(SettingsChangeStep), String }),
--:     remove_appearance_of_thing = Function({ SettingsSubject }, { Optional(SettingsChangeStep), String }),
--:     has_appearance_of_thing = Function({ SettingsSubject }, { Boolean }),
--:     update_moved_addresses = Function({ Function({ String }, { Optional(String) }) }, { Optional(String) }),
--:     change_from_saved = Function({ Json, SettingsSubject }, { Optional(SettingsChangeStep) }),
--: }

local RULES = declared.rules(declared_settings.read_layer)
-- The tables in which settings are kept by address.
local TABLES_BY_ADDRESS = { { "appearance", "by_path" }, { "by_path" } } --: is(TABLES_BY_ADDRESS, List(List(String)))

local function read_layer(fields)
	--: is(fields, Fields)
	--: returns(Layer)
	return declared.read(declared_settings.read_layer, { fields }, {}, nil, nil)
end

local function words(text)
	--: is(text, String)
	--: returns(List(String))
	local out = {} --: is(out, List(String))
	for word in text:gmatch("%S+") do out[#out + 1] = word end
	return out
end

-- The Changes that say `own` (as pdog.list_sorting has it) in a layer's table for lists of this kind. below: the filter that the layers under this one say; nil: nobody knows.
-- A filter is said whole, as each line counts by itself over the layers below: a line that is off is taken away where nothing below says it, and said as empty where something does or may.
local function arranged(layer, kind, own, below)
	--: is(layer, Layer); is(kind, String); is(own, arranging.Arranged); is(below, Optional(Map(String, String)))
	--: returns(List(Change))
	local out, to, sort, filter, layout = {}, layer.lists[kind], own.sort, own.filter, own.layout --: is(out, List(Change))
	if not to then return out end
	local function add(change)
		--: is(change, Change)
		--: returns()
		out[#out + 1] = change
	end
	if sort then
		local position = to.folder_position --: is(position, Optional(declared.Setting(String)))
		if sort.by then add(to.sort_by.create_change(sort.by)) end
		if sort.direction then add(to.direction.create_change(sort.direction)) end
		if sort.names then add(to.name_order.create_change(sort.names)) end
		if sort.folders and position then add(position.create_change(sort.folders)) end
	end
	if filter then
		local text, groups = filter.text or "", {} --: is(groups, List(String))
		add(to.filter_words.create_change((text ~= "" or not below or below.text ~= nil) and text or nil))
		for id in pairs(to.filters) do groups[#groups + 1] = id end
		table.sort(groups)
		for _, id in ipairs(groups) do
			local one, chosen = to.filters[id], filter[id] or ""
			if one then add(one.create_change((chosen ~= "" or not below or below[id] ~= nil) and words(chosen) or nil)) end
		end
	end
	if layout then
		local tiles, list = layout.tiles, layout.list
		if layout.as then add(to.view.create_change(layout.as)) end
		if tiles then add(to.tile_details.create_change(words(tiles))) end
		if list then add(to.columns.create_change(words(list))) end
		if layout.preview then add(to.side_preview.create_change(layout.preview == "true")) end
		local wide_text = layout.preview_wide
		local wide = wide_text and json.parse(wide_text)
		if type(wide) == "number" then add(to.side_preview_width_pixels.create_change(wide)) end
	end
	return out
end

-- The Changes that take away the lines of one table for lists that say its sort, filter or layout.
local function unsaid(to, what)
	--: is(to, declared_settings.ListSettings); is(what, OneOf("sort", "filter", "layout"))
	--: returns(List(Change))
	local position = to.folder_position --: is(position, Optional(declared.Setting(String)))
	if what == "sort" then
		local out = { to.sort_by.create_change(nil), to.direction.create_change(nil), to.name_order.create_change(nil) } --: is(out, List(Change))
		if position then out[#out + 1] = position.create_change(nil) end
		return out
	elseif what == "layout" then return { to.view.create_change(nil), to.columns.create_change(nil), to.tile_details.create_change(nil), to.side_preview.create_change(nil), to.side_preview_width_pixels.create_change(nil) } end
	local out = { to.filter_words.create_change(nil) } --: is(out, List(Change))
	for _, one in pairs(to.filters) do out[#out + 1] = one.create_change(nil) end
	return out
end

-- Changes to the lines of one table, without those that take away what isn't there. If the others leave the table without lines, the table goes instead, and the one around it
-- (`lists`) if it has nothing else: an empty table would still count as a setting of the place.
local function tidied(fields, all)
	--: is(fields, Fields); is(all, List(Change))
	--: returns(List(Change))
	local first, out, at, around = all[1], {}, {}, {} --: is(out, List(Change)); is(at, List(String)); is(around, List(String))
	if not first then return out end
	for i = 1, #first.names - 1 do at[i] = first.names[i] or "" end
	for i = 1, #at - 1 do around[i] = at[i] or "" end
	for _, one in ipairs(all) do if one.value ~= nil or declared.find_value(fields, one.names) ~= nil then out[#out + 1] = one end end
	if declared.find_value(fields, at) == nil or next(declared.fields_at(declared.apply_changes(fields, out), at)) ~= nil then return out end
	local has_others = false
	for name in pairs(declared.fields_at(fields, around)) do has_others = has_others or name ~= at[#at] end
	return { { names = has_others and at or around, value = nil } }
end

function M.new(o)
	--: is(o, Options)
	--: returns(AppearanceEditor)
	local look, settings_editor = o.appearance_layers, o.settings_editor
	local function choose_layer_table(subject, usual_thing_kind, is_kept_to_thing, f)
		--: is(subject, SettingsSubject); is(usual_thing_kind, Optional(OneOf("type", "path"))); is(is_kept_to_thing, Boolean); is(f, Function({ Layer }, { List(Change) }))
		--: returns(Optional(settings_editors.SettingsLayerTable), String)
		local names_of_settings = {} --: is(names_of_settings, List(List(String)))
		for i, change in ipairs(f(read_layer({}))) do names_of_settings[i] = change.names end
		return settings_editor.choose_layer_table_to_change(names_of_settings, { settings_subject = subject, settings_group = "appearance", usual_thing_kind = usual_thing_kind, is_kept_to_thing = is_kept_to_thing, is_dark_appearance = look.is_dark() })
	end
	local function change(subject, usual_thing_kind, f)
		--: is(subject, SettingsSubject); is(usual_thing_kind, Optional(OneOf("type", "path"))); is(f, Function({ Layer }, { List(Change) }))
		--: returns(Optional(SettingsChangeStep), String)
		local layer_table, error_message = choose_layer_table(subject, usual_thing_kind, false, f)
		if not layer_table then return nil, error_message end
		local settings_layer, description = layer_table.settings_layer, nil --: is(description, Optional(String))
		if settings_layer.thing_kind ~= usual_thing_kind or settings_layer.settings_document_id ~= cascades.SETTINGS_FOR_EVERYTHING_ID then description = settings_editors.describe_settings_layer(settings_layer, subject.subject_type_name) end
		return settings_editor.change_layer_table(layer_table, f(read_layer(layer_table.layer_table_fields)), subject, description)
	end
	local function change_everywhere(subject, f)
		--: is(subject, SettingsSubject); is(f, Function({ Layer }, { List(Change) }))
		--: returns(Optional(SettingsChangeStep), String)
		return change(subject, nil, f)
	end

	-- The Changes that replace the settings of the thing with the same in the table with these names.
	local function move_settings_of_thing(subject, names)
		--: is(subject, SettingsSubject); is(names, List(String))
		--: returns(Optional(SettingsChangeStep), String)
		local all, address_key = {}, subject.address_key --: is(all, List(settings_editors.SettingsDocumentChange))
		if not address_key then return nil, "This has no address." end
		for _, settings_document_id in ipairs(settings_editor.list_changeable_document_ids(subject)) do
			local fields, own_names = settings_editor.read_settings_document(settings_document_id, subject), { "appearance", "by_path", address_key } --: is(own_names, List(String))
			local own = declared.find_value(fields, own_names)
			if own ~= nil then
				local before = declared.fields_at(fields, names)
				for _, one in ipairs(declared.differences(before, declared.merge_layers(before, declared.fields_at(fields, own_names), RULES))) do
					all[#all + 1] = { settings_document_id = settings_document_id, stored_setting_names = settings_editors.join_names(names, one.names), new_setting_value = one.value }
				end
				all[#all + 1] = { settings_document_id = settings_document_id, stored_setting_names = own_names, new_setting_value = nil }
			end
		end
		return settings_editor.change_documents(all, subject, nil)
	end
	local function find_documents_with_own_settings(subject)
		--: is(subject, SettingsSubject)
		--: returns(List(String))
		local document_ids, address_key = {}, subject.address_key --: is(document_ids, List(String))
		for _, settings_document_id in ipairs(address_key and settings_editor.list_changeable_document_ids(subject) or {}) do
			if address_key and next(declared.fields_at(settings_editor.read_settings_document(settings_document_id, subject), { "appearance", "by_path", address_key })) ~= nil then document_ids[#document_ids + 1] = settings_document_id end
		end
		return document_ids
	end

	return { change_color_scheme = function(subject, which)
		local names = { "appearance", "color_scheme" } --: is(names, List(String))
		local layer_table, error_message = settings_editor.choose_layer_table_to_change({ names }, { settings_subject = subject, settings_group = "document", usual_thing_kind = nil, is_kept_to_thing = false, is_dark_appearance = false })
		if not layer_table then return nil, error_message end
		-- Where another layer says it, it has to be said here that it's as the system has it.
		local is_set_elsewhere = false
		for _, other in ipairs(settings_editor.list_layer_tables(subject, "document", false)) do
			local value = declared.find_value(other.layer_table_fields, names)
			is_set_elsewhere = is_set_elsewhere or other.settings_layer.settings_document_id ~= layer_table.settings_layer.settings_document_id and value ~= nil and value ~= "system"
		end
		local description = nil --: is(description, Optional(String))
		if layer_table.settings_layer.settings_document_id ~= cascades.SETTINGS_FOR_EVERYTHING_ID then description = settings_editors.describe_settings_layer(layer_table.settings_layer, subject.subject_type_name) end
		return settings_editor.change_layer_table(layer_table, { { names = names, value = which or is_set_elsewhere and "system" or nil } }, subject, description)
	end, find_chosen_color_scheme = function()
		local scheme = look.scheme()
		return scheme ~= "system" and scheme or nil
	end, change_appearance_of_thing = function(subject, f) return change(subject, "path", f) end, change_appearance_everywhere = change_everywhere, increase_window_transparency = function(subject, by)
		local before = look.get_theme(subject.subject_type_name, subject.address_key).window
		local after = math.floor(math.max(0, math.min(1, before - by)) * 100 + 0.5) / 100
		if math.abs(after - before) < 0.005 then return nil, by > 0 and "The window is already fully transparent." or "The window is already opaque." end
		return change_everywhere(subject, function(layer) return { layer.opacity.window.create_change(after), layer.opacity.search_window.create_change(after), layer.opacity.menu.create_change(after) } end)
	end, change_text_editor_setting = function(subject, f) return change_everywhere(subject, function(layer) return { f(layer.text_editor) } end) end, move_appearance_to_type = function(subject)
		return move_settings_of_thing(subject, { "appearance", "by_type", subject.subject_type_name or "interface" })
	end, move_appearance_to_all = function(subject) return move_settings_of_thing(subject, { "appearance", "default" }) end, arrange_list = function(subject, kind, own)
		local below_lists = look.get_theme(kind, nil).lists[kind]
		-- Of a list, its own order is changed, even if that of all lists of this kind is set.
		local layer_table, error_message = choose_layer_table(subject, "path", true, function(layer) return arranged(layer, kind, own, nil) end)
		if not layer_table then return nil, error_message end
		return settings_editor.change_layer_table(layer_table, tidied(layer_table.layer_table_fields, arranged(read_layer(layer_table.layer_table_fields), kind, own, layer_table.settings_layer.thing_kind == "path" and below_lists and below_lists.filter or nil)), subject, nil)
	end, arrange_all_lists = function(subject, kind, what)
		local now, all = look.get_theme(kind, subject.address_key).lists[kind], {} --: is(all, List(settings_editors.SettingsDocumentChange))
		if not now then return nil, "" end
		local new = { sort = nil, filter = nil, layout = nil } --: is(new, arranging.Arranged)
		if what == "sort" then new.sort = now.sort elseif what == "layout" then new.layout = now.layout else new.filter = now.filter end
		-- As if this list had no settings of its own.
		local layer_table, error_message = choose_layer_table({ subject_type_name = kind, address_key = nil, tab_settings_store = subject.tab_settings_store }, "type", false, function(layer) return arranged(layer, kind, new, nil) end)
		if not layer_table then return nil, error_message end
		for _, settings_document_id in ipairs(settings_editor.list_changeable_document_ids(subject)) do
			local by_address = declared.fields_at(settings_editor.read_settings_document(settings_document_id, subject), { "appearance", "by_path" })
			for address_key in pairs(by_address) do
				local fields = declared.fields_at(by_address, { address_key })
				local lists = read_layer(fields).lists[kind]
				for _, one in ipairs(lists and tidied(fields, unsaid(lists, what)) or {}) do
					all[#all + 1] = { settings_document_id = settings_document_id, stored_setting_names = settings_editors.join_names({ "appearance", "by_path", address_key }, one.names), new_setting_value = one.value }
				end
			end
		end
		local stored_document_id, first_names = cascades.stored_document_from_id(layer_table.settings_layer.settings_document_id)
		for _, one in ipairs(arranged(read_layer(layer_table.layer_table_fields), kind, new, nil)) do
			all[#all + 1] = { settings_document_id = stored_document_id, stored_setting_names = settings_editors.join_names(settings_editors.join_names(first_names, layer_table.table_names), one.names), new_setting_value = one.value }
		end
		return settings_editor.change_documents(all, subject, settings_editors.describe_changed_preset(layer_table.settings_layer, subject.subject_type_name))
	end, remove_appearance_of_thing = function(subject)
		local all, address_key = {}, subject.address_key or "" --: is(all, List(settings_editors.SettingsDocumentChange))
		for i, settings_document_id in ipairs(find_documents_with_own_settings(subject)) do all[i] = { settings_document_id = settings_document_id, stored_setting_names = { "appearance", "by_path", address_key }, new_setting_value = nil } end
		return settings_editor.change_documents(all, subject, nil)
	end, has_appearance_of_thing = function(subject) return #find_documents_with_own_settings(subject) > 0 end, update_moved_addresses = function(after)
		local subject = { subject_type_name = nil, address_key = nil, tab_settings_store = nil } --: is(subject, SettingsSubject)
		local all = {} --: is(all, List(settings_editors.SettingsDocumentChange))
		for _, settings_document_id in ipairs(settings_editor.list_changeable_document_ids(subject)) do
			local fields = settings_editor.read_settings_document(settings_document_id, subject)
			for _, table_names in ipairs(TABLES_BY_ADDRESS) do
				local by_address = declared.fields_at(fields, table_names)
				for address_key, settings_of_thing in pairs(by_address) do
					local new_address_key = after(address_key)
					if new_address_key and new_address_key ~= address_key then
						all[#all + 1] = { settings_document_id = settings_document_id, stored_setting_names = settings_editors.join_names(table_names, { address_key }), new_setting_value = nil }
						all[#all + 1] = { settings_document_id = settings_document_id, stored_setting_names = settings_editors.join_names(table_names, { new_address_key }), new_setting_value = settings_of_thing }
					end
				end
			end
		end
		if #all == 0 then return nil end
		local step, error_message = settings_editor.change_documents(all, subject, nil)
		if step then return nil end
		return error_message
	end, change_from_saved = settings_editor.step_from_saved }
end

return M
