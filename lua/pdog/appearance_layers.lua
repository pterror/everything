-- What the tables `appearance` of the settings documents mean for a thing: their layers, put over each other (pdog.settings_cascade). docs/settings.md has their order.
--
--   look_layers.new(first) -> Look. first: such a table with what is usual for a color scheme or a type of file (pdog.default_configuration)
--   Look:
--     set(documents): those with the person's settings, without that of a tab
--     seen(type, key, least) -> pdog.theme's Seen for a thing of that type at that path; nil: for things that don't belong to one. least: how opaque the window is at least; nil: as set
--     seen_in(type, key, least, states, is_paper, tab_settings) -> the same for a thing in a window. states: those the window is in, of declared_settings.STATES; the tables of each are put over all others, in that
--       order. is_paper: its view shows text that has to be read, unless the settings say (`stacking`); then a window that is over another one is more opaque. tab_settings: those of its tab; nil: none
--     holds(names) -> what counts for a setting there that isn't set, as data.description's; nil: that isn't known
--     is_dark(), scheme(): "dark", "light" or "system". by_desktop(is_dark), blurs(can), can_blur(): what the desktop says. redress(): something else that the looks depend on has changed
--   look_layers.choice_of(font) -> a text.font_choice
local cascades = require("pdog.settings_cascade")
local changes = require("object_store.change_tracking")
local choices = require("text.font_choice")
local declared = require("data.declared")
local declared_settings = require("pdog.settings_schema")
local json = require("web.json")
local seens = require("pdog.theme")

local M = {}

--: local Fields = declared.Fields
--: local Layer = declared_settings.Layer
--: AppearanceLayers = {
--:     set = Function({ List(cascades.SettingsDocument) }, {}),
--:     holds = Function({ List(String) }, { Optional(String) }),
--:     get_theme = Function({ Optional(String), Optional(String), Optional(Number) }, { seens.Theme }),
--:     seen_in = Function({ Optional(String), Optional(String), Optional(Number), List(String), Boolean, Optional(Fields) }, { seens.Theme }),
--:     scheme = Function({}, { String }),
--:     is_dark = Function({}, { Boolean }),
--:     blurs = Function({ Boolean }, {}),
--:     can_blur = Function({}, { Boolean }),
--:     by_desktop = Function({ Boolean }, {}),
--:     redress = Function({}, {}),
--: }

local function read(layers, names, said)
	--: is(layers, List(Fields)); is(names, List(String)); is(said, Optional(Map(String, String)))
	--: returns(Layer)
	return declared.read(declared_settings.read_layer, layers, names, nil, said)
end

function M.choice_of(font)
	--: is(font, declared_settings.Font)
	--: returns(choices.FontChoice)
	return { family = font.family.explicit_value, fallback_families = font.fallback_families.explicit_value, size_scale = font.size_scale.explicit_value, weight = font.weight.explicit_value, features = font.opentype_features.value, axes = font.variation_axes.value }
end

function M.new(first)
	--: is(first, Fields)
	--: returns(AppearanceLayers)
	local noted, documents, known, held, is_blurred, wants_dark = changes.create_change_log(), {}, {}, {}, false, false
	--: is(documents, List(cascades.SettingsDocument)); is(known, Map(String, seens.Theme)); is(held, Map(String, Map(String, String)))
	-- By what counts of what was asked: a state whose tables say nothing gives the same Seen as without it, so that nothing is drawn again when a window gets into it.
	local settled = {} --: is(settled, Map(String, seens.Theme))
	local function other()
		known, held, settled = {}, {}, {}
		noted:record_change("")
	end
	local function with_tab(tab_settings)
		--: is(tab_settings, Optional(Fields))
		--: returns(List(cascades.SettingsDocument))
		if not tab_settings or next(tab_settings) == nil then return documents end
		local all = { unpack(documents) } --: is(all, List(cascades.SettingsDocument))
		all[#all + 1] = { settings_document_id = cascades.SETTINGS_OF_TAB_ID, document_fields = tab_settings }
		return all
	end
	local function resolve(type_name, key, tab_settings)
		--: is(type_name, Optional(String)); is(key, Optional(String)); is(tab_settings, Optional(Fields))
		--: returns(cascades.ResolvedSettingsCascade)
		return cascades.resolve_settings_cascade(with_tab(tab_settings), { subject_type_name = type_name, address_key = key })
	end
	local function scheme_of(resolved)
		--: is(resolved, cascades.ResolvedSettingsCascade)
		--: returns(String)
		for i = #resolved.settings_layers, 1, -1 do
			local settings_layer = resolved.settings_layers[i]
			local said = settings_layer and not settings_layer.thing_kind and declared.find_value(settings_layer.document_fields, { "appearance", "color_scheme" })
			if type(said) == "string" and (said == "dark" or said == "light" or said == "system") then return said end
		end
		return "system"
	end
	local general = nil --: is(general, Optional(cascades.ResolvedSettingsCascade))
	local function scheme()
		--: returns(String)
		noted:record_read("")
		general = general or resolve(nil, nil, nil)
		return scheme_of(general)
	end
	local function is_dark_as(said)
		--: is(said, String)
		--: returns(Boolean)
		if said == "system" then return wants_dark end
		return said == "dark"
	end
	local function is_dark()
		--: returns(Boolean)
		return is_dark_as(scheme())
	end
	-- The layers of these tables that apply to a thing, the last one counting most. state: only what they say for windows in that state. out: they're added to these.
	local function stack(tables, shade, type_name, key, state, out)
		--: is(tables, List(Fields)); is(shade, Optional(String)); is(type_name, Optional(String)); is(key, Optional(String)); is(state, Optional(String)); is(out, List(Fields))
		--: returns(List(Fields))
		local function add(table_, names)
			--: is(table_, Fields); is(names, List(String))
			--: returns()
			if state then names[#names + 1] = state end
			local fields = declared.fields_at(table_, names)
			if next(fields) ~= nil then out[#out + 1] = fields end
		end
		for _, one in ipairs(tables) do
			add(one, { "default" })
			if shade then add(one, { shade }) end
			if type_name then add(one, { "by_type", type_name }) end
			if key then add(one, { "by_path", key }) end
		end
		return out
	end
	-- The same of the person's settings, in the order that they have set. Those for a state count more than all others.
	local function own_stack(resolved, shade, state, out)
		--: is(resolved, cascades.ResolvedSettingsCascade); is(shade, String); is(state, Optional(String)); is(out, List(Fields))
		--: returns(List(Fields))
		for _, settings_layer in ipairs(resolved.settings_layers) do
			local function add(names)
				--: is(names, List(String))
				--: returns()
				local fields = declared.fields_at(settings_layer.document_fields, names)
				if state then fields = declared.fields_at(fields, { state }) end
				if next(fields) ~= nil then out[#out + 1] = fields end
			end
			add(settings_layer.appearance_table_names)
			if not settings_layer.thing_kind then add({ "appearance", shade }) end
		end
		return out
	end
	local function has_settings_of_thing(key)
		--: is(key, String)
		--: returns(Boolean)
		local all = {} --: is(all, List(Fields))
		for _, document in ipairs(documents) do all[#all + 1] = document.document_fields end
		for _, preset in pairs(cascades.read_presets(documents)) do all[#all + 1] = preset end
		for _, fields in ipairs(all) do
			if next(declared.fields_at(fields, { "appearance", "by_path", key })) ~= nil or next(declared.fields_at(fields, { "by_path", key })) ~= nil then return true end
		end
		return false
	end
	-- Only things with their own settings get their own look.
	local function seen(type_name, key, least, states, is_paper, tab_settings)
		--: is(type_name, Optional(String)); is(key, Optional(String)); is(least, Optional(Number)); is(states, List(String)); is(is_paper, Boolean); is(tab_settings, Optional(Fields))
		--: returns(seens.Theme)
		noted:record_read("")
		local own_key = key and has_settings_of_thing(key) and key or nil
		local of_tab = tab_settings and next(tab_settings) ~= nil and "\0tab " .. json.serialize_surrogateescape({ discriminator = "object", fields = tab_settings }) or ""
		local of = (type_name or "") .. "\0" .. (own_key or "") .. of_tab
		local at = of .. (least and "\0" .. least or "") .. (#states > 0 and "\0" .. table.concat(states, " ") or "") .. (is_paper and "\0paper" or "")
		local before = known[at]
		if before then return before end
		local kind = type_name or "interface"
		local resolved = resolve(kind, own_key, tab_settings)
		local shade = is_dark_as(scheme_of(resolved)) and "dark" or "light"
		local layers, counted, is_over = own_stack(resolved, shade, nil, stack({ first }, shade, kind, own_key, nil, {})), {}, false --: is(counted, List(String))
		for _, state in ipairs(declared_settings.STATES) do
			local is_in = false
			for _, one in ipairs(states) do is_in = is_in or one == state end
			local count = #layers
			if is_in then own_stack(resolved, shade, state, stack({ first }, shade, kind, own_key, state, layers)) end
			if #layers > count then counted[#counted + 1] = state end
			is_over = is_over or is_in and state == "over_window"
		end
		local layer = read(layers, {}, nil)
		local needs, window = layer.stacking.needs_readable_background.value, layer.opacity.window.value
		if needs == nil then needs = is_paper end
		local gain = is_over and needs and layer.stacking.opacity_gain.value or 0
		if gain > 0 and window < 1 then least = math.max(least or 0, window + (1 - window) * gain) end
		local same = of .. "\0" .. (least or "") .. "\0" .. table.concat(counted, " ") .. (needs and "\0readable" or "")
		local new = settled[same]
		if not new then
			local is_opacity_set = read(own_stack(resolved, shade, nil, {}), {}, nil).opacity.window.explicit_value ~= nil
			new = seens.new(layer, is_blurred, least, M.choice_of(layer.font), M.choice_of(layer.code_font), is_opacity_set, needs)
			settled[same] = new
		end
		known[at] = new
		return new
	end
	local NO_STATES = {} --: is(NO_STATES, List(String))
	return { seen_in = seen, set = function(all)
		documents, general = all, nil
		other()
	end, get_theme = function(type_name, key, least) return seen(type_name, key, least, NO_STATES, false, nil) end, scheme = scheme, is_dark = is_dark, holds = function(names)
		local which, name = names[2] or "", names[3]
		local is_shade, is_named = which == "light" or which == "dark", which == "by_type" or which == "by_path"
		if not (which == "default" or is_shade or is_named and name) then return nil end
		local at = { "appearance", which } --: is(at, List(String))
		if is_named and name then at[3] = name end
		local path = declared.path(at)
		local said = held[path]
		if not said then
			said = {}
			local shade = nil --: is(shade, Optional(String))
			if is_shade then shade = which elseif is_named then shade = is_dark() and "dark" or "light" end
			local everything = cascades.find_settings_document(documents, cascades.SETTINGS_FOR_EVERYTHING_ID)
			read(stack({ first, everything and declared.fields_at(everything.document_fields, { "appearance" }) or {} }, shade, which == "by_type" and name or nil, which == "by_path" and name or nil, nil, {}), at, said)
			held[path] = said
		end
		return said[declared.path(names)]
	end, blurs = function(whether)
		if whether == is_blurred then return end
		is_blurred = whether
		other()
	end, can_blur = function() return is_blurred end, redress = other, by_desktop = function(whether)
		if whether == wants_dark then return end
		wants_dark = whether
		other()
	end }
end

return M
