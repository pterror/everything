-- Composes layers of settings (docs/settings.md, "Layers"). A settings document has the structure of settings.toml. There is one for everything, one for the device and one for the tab; each preset is one as well, in the
-- table `presets` of the one for everything. The tables by_type and by_path in a document are layers of their own.
--
-- Of two layers, the one counts more that has the first layer kind in the layer order that the other one doesn't have. So with the order "device", "path", "everything", what a device says about a path counts more than what
-- it says in general, and both count more than what the document for everything says about the path.
local declared = require("data.declared")
local json = require("web.json")

local M = {}

--: local Json = json.Json
--: local Fields = declared.Fields
--: SettingsDocumentReference = { settings_document_id = String }
--: SettingsDocument = { settings_document_id = String, document_fields = Fields }
-- type_name, address_key: nil: of no thing in particular.
--: SettingsContext = { subject_type_name = Optional(String), address_key = Optional(String) }
-- general_table_names, appearance_table_names: where in the document the settings of this layer are. thing_kind: what the layer is limited to besides the document.
--: SettingsLayer = { settings_document_id = String, document_fields = Fields, thing_kind = Optional(OneOf("type", "path")), layer_kinds = List(String), general_table_names = List(String), appearance_table_names = List(String) }
--: extends(SettingsDocument, SettingsDocumentReference); extends(SettingsLayer, SettingsDocument)
-- enabling_layers: those that turn it on, the one that counts most first.
--: EnabledPreset = { preset_name = String, enabling_layers = List(SettingsLayer) }
-- settings_layers: those that apply, the one that counts least first, also those without any settings. is_layer_order_circular: the order or the presets contradict themselves, so there is no result that is its own reason.
--: ResolvedSettingsCascade = { layer_order = List(String), enabled_presets = List(EnabledPreset), settings_layers = List(SettingsLayer), is_layer_order_circular = Boolean }

-- Ids of settings documents, which are also the kinds of their layers. A preset has the prefix and its name.
M.SETTINGS_FOR_EVERYTHING_ID, M.SETTINGS_OF_DEVICE_ID, M.SETTINGS_OF_TAB_ID, M.PRESET_ID_PREFIX = "everything", "device", "tab", "preset:"
M.DEFAULT_SETTINGS_LAYER_ORDER = { "tab", "device", "path", "type", "everything" } --: is(M.DEFAULT_SETTINGS_LAYER_ORDER, List(String))

function M.preset_name_from_layer_kind(layer_kind)
	--: is(layer_kind, String)
	--: returns(Optional(String))
	return layer_kind:match("^preset:(.+)$")
end
local preset_name_from_layer_kind = M.preset_name_from_layer_kind

local function read_texts(value)
	--: is(value, Optional(Json))
	--: returns(List(String))
	local texts = {} --: is(texts, List(String))
	for _, item in ipairs(type(value) == "table" and value.discriminator == "list" and value.items or {}) do if type(item) == "string" then texts[#texts + 1] = item end end
	return texts
end
M.read_texts = read_texts

local function index_of(list, text)
	--: is(list, List(String)); is(text, String)
	--: returns(Optional(Number))
	for i, item in ipairs(list) do if item == text then return i end end
	return nil
end

function M.find_settings_document(documents, settings_document_id)
	--: is(documents, List(SettingsDocument)); is(settings_document_id, String)
	--: returns(Optional(SettingsDocument))
	for _, document in ipairs(documents) do if document.settings_document_id == settings_document_id then return document end end
	return nil
end

function M.read_presets(documents)
	--: is(documents, List(SettingsDocument))
	--: returns(Map(String, Fields))
	local everything, presets = M.find_settings_document(documents, M.SETTINGS_FOR_EVERYTHING_ID), {} --: is(presets, Map(String, Fields))
	for preset_name in pairs(everything and declared.fields_at(everything.document_fields, { "presets" }) or {}) do presets[preset_name] = everything and declared.fields_at(everything.document_fields, { "presets", preset_name }) or {} end
	return presets
end

-- Where the settings of a document are in the document that is stored, and which one that is.
function M.stored_document_from_id(settings_document_id)
	--: is(settings_document_id, String)
	--: returns(String, List(String))
	local preset_name = preset_name_from_layer_kind(settings_document_id)
	if preset_name then return M.SETTINGS_FOR_EVERYTHING_ID, { "presets", preset_name } end
	return settings_document_id, {}
end

local function counts_more(layer, other_layer, layer_order)
	--: is(layer, SettingsLayer); is(other_layer, SettingsLayer); is(layer_order, List(String))
	--: returns(Boolean)
	for _, layer_kind in ipairs(layer_order) do
		local has, other_has = index_of(layer.layer_kinds, layer_kind) ~= nil, index_of(other_layer.layer_kinds, layer_kind) ~= nil
		if has ~= other_has then return has end
	end
	return false
end

local function list_settings_layers(documents, presets, layer_order, context)
	--: is(documents, List(SettingsDocument)); is(presets, Map(String, Fields)); is(layer_order, List(String)); is(context, SettingsContext)
	--: returns(List(SettingsLayer))
	local layers, type_name, address_key = {}, context.subject_type_name, context.address_key --: is(layers, List(SettingsLayer))
	local function add_document(settings_document_id, fields)
		--: is(settings_document_id, String); is(fields, Fields)
		--: returns()
		local function add_layer(thing_kind, general_table_names, appearance_table_names)
			--: is(thing_kind, Optional(OneOf("type", "path"))); is(general_table_names, List(String)); is(appearance_table_names, List(String))
			--: returns()
			local layer_kinds = {} --: is(layer_kinds, List(String))
			if settings_document_id ~= M.SETTINGS_FOR_EVERYTHING_ID or not thing_kind then layer_kinds[1] = settings_document_id end
			if thing_kind then layer_kinds[#layer_kinds + 1] = thing_kind end
			layers[#layers + 1] = { settings_document_id = settings_document_id, document_fields = fields, thing_kind = thing_kind, layer_kinds = layer_kinds, general_table_names = general_table_names, appearance_table_names = appearance_table_names }
		end
		add_layer(nil, {}, { "appearance", "default" })
		if type_name then add_layer("type", { "by_type", type_name }, { "appearance", "by_type", type_name }) end
		if address_key then add_layer("path", { "by_path", address_key }, { "appearance", "by_path", address_key }) end
	end
	for _, document in ipairs(documents) do add_document(document.settings_document_id, document.document_fields) end
	for _, layer_kind in ipairs(layer_order) do
		local preset_name = preset_name_from_layer_kind(layer_kind)
		local preset = preset_name and presets[preset_name]
		if preset then add_document(layer_kind, preset) end
	end
	table.sort(layers, function(layer, other_layer) return counts_more(other_layer, layer, layer_order) end)
	return layers
end

-- The presets that these layers turn on, those in the layer that counts most first. A layer that turns a preset off hides what layers that count less say about it.
local function list_enabled_presets(layers, presets)
	--: is(layers, List(SettingsLayer)); is(presets, Map(String, Fields))
	--: returns(List(EnabledPreset))
	local enabled_presets, is_listed = {}, {} --: is(enabled_presets, List(EnabledPreset)); is(is_listed, Set(String))
	local function list_enabling_layers(preset_name)
		--: is(preset_name, String)
		--: returns(List(SettingsLayer))
		local enabling_layers = {} --: is(enabling_layers, List(SettingsLayer))
		for i = #layers, 1, -1 do
			local layer = layers[i]
			if not layer then break end
			local fields = declared.fields_at(layer.document_fields, layer.general_table_names)
			if index_of(read_texts(fields.enabled_presets), preset_name) then enabling_layers[#enabling_layers + 1] = layer elseif index_of(read_texts(fields.disabled_presets), preset_name) then break end
		end
		return enabling_layers
	end
	for i = #layers, 1, -1 do
		local layer = layers[i]
		for _, preset_name in ipairs(layer and read_texts(declared.fields_at(layer.document_fields, layer.general_table_names).enabled_presets) or {}) do
			local enabling_layers = list_enabling_layers(preset_name)
			if presets[preset_name] and not is_listed[preset_name] and #enabling_layers > 0 then enabled_presets[#enabled_presets + 1] = { preset_name = preset_name, enabling_layers = enabling_layers } end
			is_listed[preset_name] = true
		end
	end
	return enabled_presets
end

-- The whole order that a value of the setting layer_order means. Kinds that it doesn't name count less, in the default order. Presets that it doesn't name are right above the layer that turns them on.
local function complete_layer_order(chosen_order, enabled_presets)
	--: is(chosen_order, List(String)); is(enabled_presets, List(EnabledPreset))
	--: returns(List(String))
	local layer_order, is_enabled = {}, {} --: is(layer_order, List(String)); is(is_enabled, Set(String))
	for _, enabled_preset in ipairs(enabled_presets) do is_enabled[M.PRESET_ID_PREFIX .. enabled_preset.preset_name] = true end
	for _, layer_kind in ipairs(chosen_order) do
		if (is_enabled[layer_kind] or index_of(M.DEFAULT_SETTINGS_LAYER_ORDER, layer_kind)) and not index_of(layer_order, layer_kind) then layer_order[#layer_order + 1] = layer_kind end
	end
	for _, layer_kind in ipairs(M.DEFAULT_SETTINGS_LAYER_ORDER) do if not index_of(layer_order, layer_kind) then layer_order[#layer_order + 1] = layer_kind end end
	-- A preset can be turned on by another one that comes later in the list.
	local is_any_added = true
	while is_any_added do
		is_any_added = false
		for _, enabled_preset in ipairs(enabled_presets) do
			local layer_kind, top_index = M.PRESET_ID_PREFIX .. enabled_preset.preset_name, nil --: is(top_index, Optional(Number))
			for _, enabling_layer in ipairs(enabled_preset.enabling_layers) do for _, enabling_kind in ipairs(enabling_layer.layer_kinds) do
				local index = index_of(layer_order, enabling_kind)
				if index and (not top_index or index < top_index) then top_index = index end
			end end
			if top_index and not index_of(layer_order, layer_kind) then
				table.insert(layer_order, top_index, layer_kind)
				is_any_added = true
			end
		end
	end
	return layer_order
end

-- documents: in any order, each id at most once.
function M.resolve_settings_cascade(documents, context)
	--: is(documents, List(SettingsDocument)); is(context, SettingsContext)
	--: returns(ResolvedSettingsCascade)
	local presets, layer_order, is_known_order = M.read_presets(documents), M.DEFAULT_SETTINGS_LAYER_ORDER, {} --: is(is_known_order, Set(String))
	while true do
		local layers, chosen_order = list_settings_layers(documents, presets, layer_order, context), {} --: is(chosen_order, List(String))
		for _, layer in ipairs(layers) do
			local texts = read_texts(declared.find_value(layer.document_fields, { "layer_order" }))
			if not layer.thing_kind and #texts > 0 then chosen_order = texts end
		end
		local enabled_presets = list_enabled_presets(layers, presets)
		local new_order = complete_layer_order(chosen_order, enabled_presets)
		local order_text, new_order_text = table.concat(layer_order, "\n"), table.concat(new_order, "\n")
		is_known_order[order_text] = true
		if is_known_order[new_order_text] then return { layer_order = layer_order, enabled_presets = enabled_presets, settings_layers = layers, is_layer_order_circular = new_order_text ~= order_text } end
		layer_order = new_order
	end
end

return M
