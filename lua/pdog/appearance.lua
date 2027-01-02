-- How things look, by the settings (pdog.settings), and the actions that change it. docs/settings.md describes them; pdog.settings_schema has them all.
--
--   look.new({ first, settings, settings_document_store, usual_font }) -> Looks
--     first: as pdog.appearance_layers has it. settings, settings_document_store: pdog.layered_settings'
--     usual_font(is_code) -> the name of the font that text has without a setting
--   Looks: appearance_editor: of pdog.appearance_changes. settings_editor: of pdog.settings_editor, for all settings. And
--     seen(type, key, least) -> pdog.theme's Seen for a thing of that type at that path; nil: for things that don't belong to one. least: how opaque the window is at least; nil: as set. Whoever calls it while drawing is notified when it changes
--     blurs(whether), by_desktop(is_dark): the desktop's capabilities and theme. redress(): something else that the looks depend on has changed, such as the setting `still`. is_dark() -> whether the dark colors are used
--     follow(f) -> stop: calls f() after any change of the settings
--     holds(names) -> what counts for a setting of the file that isn't there, as data.description's; nil: that isn't known. note(names, said): the same for data.description's note
local declared = require("data.declared")
local declared_settings = require("pdog.settings_schema")
local effects = require("backdrop.effects")
local layered = require("pdog.appearance_layers")
local look_changes = require("pdog.appearance_changes")
local own_settings = require("pdog.settings")
local settings_editors = require("pdog.settings_editor")
local seens = require("pdog.theme")

local M = {}

--: Options = { first = declared.Fields, settings = own_settings.Settings, settings_document_store = settings_editors.SettingsDocumentStore, usual_font = Optional(Function({ Boolean }, { Optional(String) })) }
--: is_data_type(Options)
--: extends(Options, settings_editors.SettingsEditorDependencies)
--: Looks = {
--:     get_theme = Function({ Optional(String), Optional(String), Optional(Number) }, { seens.Theme }),
--:     seen_in = Optional(Function({ Optional(String), Optional(String), Optional(Number), List(String), Boolean, Optional(declared.Fields) }, { seens.Theme })),
--:     is_dark = Function({}, { Boolean }),
--:     blurs = Function({ Boolean }, {}),
--:     by_desktop = Function({ Boolean }, {}),
--:     redress = Function({}, {}),
--:     follow = Function({ Function({}, {}) }, { Function({}, {}) }),
--:     holds = Function({ List(String) }, { Optional(String) }),
--:     note = Function({ List(String), String }, { Optional(String) }),
--:     appearance_editor = look_changes.AppearanceEditor,
--:     settings_editor = settings_editors.SettingsEditor,
--: }

function M.new(o)
	--: is(o, Options)
	--: returns(Looks)
	local settings = o.settings
	local look = layered.new(o.first)
	local followers = {} --: is(followers, Set(Function({}, {})))
	local usual = {} --: is(usual, Map(String, String))
	settings.follow(function()
		usual = {}
		look.set(o.settings_document_store.list_settings_documents())
		for f in pairs(followers) do f() end
		return {}
	end)
	local function holds(names)
		--: is(names, List(String))
		--: returns(Optional(String))
		local said = names[1] == "appearance" and look.holds(names) or nil
		if said then return said end
		local of_font = names[#names - 1]
		if names[#names] == "family" and (of_font == "font" or of_font == "code_font") then return o.usual_font and o.usual_font(of_font == "code_font") or nil end
		if next(usual) == nil then declared.read(declared_settings.read, { settings.fields() }, {}, nil, usual) end
		return usual[declared.path(names)]
	end
	-- What the desktop or the browser draws behind windows only takes a part of the effects.
	local function note(names, said)
		--: is(names, List(String)); is(said, String)
		--: returns(Optional(String))
		local at = 0
		for i, name in ipairs(names) do if name == "backdrop_effects" then at = i break end end
		local surface, last = names[at + 1], names[#names]
		if at == 0 or not surface or surface ~= "window" and surface ~= "search_window" and not surface:find("^%d+$") then return nil end
		local where = surface == "search_window" and "behind the search window" or "behind windows"
		if last == "kind" then
			local kind = effects.find_effect_type(said)
			if not kind then return nil end
			if not kind.css and kind.id ~= "noise" then return "Not used " .. where .. "." end
			if kind.id ~= "blur" then return "Only used in web pages when " .. where .. "." end
			return not look.can_blur() and "Not used " .. where .. ": the desktop doesn't support blur for them." or nil
		end
		if last == "radius" then return "Only used in web pages when " .. where .. ": the desktop decides how strong the blur is." end
		return (last == "method" or last == "passes") and "Not used " .. where .. "." or nil
	end
	local settings_editor = settings_editors.create_settings_editor({ settings_document_store = o.settings_document_store })
	return { get_theme = look.get_theme, seen_in = look.seen_in, is_dark = look.is_dark, blurs = look.blurs, by_desktop = look.by_desktop, redress = look.redress, holds = holds, note = note, follow = function(f)
		--: is(f, Function({}, {}))
		followers[f] = true
		return function() followers[f] = nil end
	end, settings_editor = settings_editor, appearance_editor = look_changes.new({ appearance_layers = look, settings_editor = settings_editor }) }
end

return M
