-- What can be in settings.toml: each setting once, with its type, its default and its description. The app reads the settings through this, and the settings window, the messages about the file and the schema for editors
-- are made from it (data.declared). docs/settings.md has the rules for names, and how layers and `default` work together.
--
--   read(at) -> Settings. read_layer(at) -> Layer: one table of `appearance`. NONE: the Settings of an empty file, to change settings with: NONE.desktop.keep_running_without_windows.to(true)
--   MOST_EDGE: the widest edge of a nine-patch, in pixels. READABLE: the least opacity of the marking menu and similar panels, unless it's set for them: they're over the text of the window
-- at.known has the names that only the running app knows: "commands", "types" (of files) and "graphics_cards".
local arranging = require("pdog.list_sorting")
local cascades = require("pdog.settings_cascade")
local cameras = require("model_3d.camera")
local clipboard_kind = require("clipboard.rule_kind")
local clipboard_rules = require("clipboard.rules")
local declared = require("data.declared")
local effect_kinds = require("backdrop.effect_interface")
local effects = require("backdrop.effects")
local filling = require("ui.object_fit")
local format_names = require("data.format_names")
local json = require("web.json")
local list_kinds = require("pdog.list_types")
local notations = require("colors.notation")
local web_rules = require("pdog.web_rules")

local M = {}

--: local At = declared.TableContext
--: local Known = declared.NameSuggestion
local setting, optional, entries, section, cascade, named = declared.setting, declared.optional, declared.entries, declared.section, declared.cascade, declared.named
local SWITCH, TEXT, COLOR, number, whole, choice, list = declared.SWITCH, declared.TEXT, declared.COLOR, declared.number, declared.integer, declared.choice, declared.list

M.MOST_EDGE = 65535
local TEXTS = list(TEXT) --: is(TEXTS, declared.ValueType(List(String)))

-- Appearance -----------------------------------------------------------------------------------------------------

local Font = {}
Font.__index = Font
function Font.read(at, format)
	--: is(at, At); is(format, String)
	--: returns(Font)
	local face = declared.text({ discriminator = "text", format = format }, function(text) return text ~= "" end, "the name of a font or the path of its file")
	local faces = list(face) --: is(faces, declared.ValueType(List(String)))
	return setmetatable({
		family = optional(at, "family", face, "Installed font name, path of a font file, or sans-serif, serif or monospace for the system default."),
		fallback_families = optional(at, "fallback_families", faces, "Fallback fonts for missing glyphs, in order. The system's fallbacks follow."),
		size_scale = setting(at, "size_scale", number(0.5, 4), 1, "Size of this font, relative to normal."),
		weight = setting(at, "weight", number(1, 1000), 400, "400: regular, 700: bold."),
		-- What is said of another font doesn't fit this one.
		opentype_features = entries(at, "opentype_features", whole(0, 65535), {}, "OpenType features by tag, such as ss01 or liga. 1: on, 0: off.", { hidden_by_name = "family" }),
		variation_axes = entries(at, "variation_axes", number(-32768, 32767), {}, "Variable font axes by tag, such as opsz.", { hidden_by_name = "family" }),
	}, Font)
end

local READABLE = 0.9
M.READABLE = READABLE
local function readable(value, from)
	--: is(value, Number); is(from, String)
	--: returns(Number)
	return from == "marking_menu" and value or math.max(value, READABLE)
end
local PART = number(0, 1)

local Opacity = {}
Opacity.__index = Opacity
function Opacity.read(at)
	--: is(at, At)
	--: returns(Opacity)
	return setmetatable({
		default = optional(at, "default", PART, "Everything below that isn't set."),
		window = setting(at, "window", PART, 0.75, "Windows."),
		search_window = setting(at, "search_window", PART, 0.8, "The search window."),
		menu = setting(at, "menu", PART, 0.9, "Menus."),
		marking_menu = setting(at, "marking_menu", PART, READABLE, "The marking menu. Default: as menus, but at least 0.9.", { fallback_names = { "menu" }, adjusted = readable }),
		panel = setting(at, "panel", PART, READABLE, "Sort and filter panels, and completion suggestions. Default: as the marking menu.", { fallback_names = { "marking_menu", "menu" }, adjusted = readable }),
		folder_item = setting(at, "folder_item", PART, 0.75, "Text previews in folders. Default: as windows.", { fallback_names = { "window" } }),
		border = setting(at, "border", PART, 1, "Lines and borders."),
	}, Opacity)
end

local EFFECTS = list(effects.KIND) --: is(EFFECTS, declared.ValueType(List(effect_kinds.Effect)))
local BackdropEffects = {}
BackdropEffects.__index = BackdropEffects
function BackdropEffects.read(at)
	--: is(at, At)
	--: returns(BackdropEffects)
	return setmetatable({
		default = optional(at, "default", EFFECTS, "Everything below that isn't set. [{ kind = \"blur\" }]: blurred. []: none."),
		window = optional(at, "window", EFFECTS, "Windows. Default: blurred, unless fully transparent."),
		search_window = optional(at, "search_window", EFFECTS, "The search window. Default: blurred, unless fully transparent."),
		menu = optional(at, "menu", EFFECTS, "Menus."),
		marking_menu = optional(at, "marking_menu", EFFECTS, "Default: as menus.", { fallback_names = { "menu" } }),
		panel = optional(at, "panel", EFFECTS, "Default: as the marking menu.", { fallback_names = { "marking_menu", "menu" } }),
	}, BackdropEffects)
end

local DIRECTION, NAME_ORDER, FOLDER_POSITION, VIEW = choice({ "ascending", "descending" }), choice({ "natural", "plain" }), choice({ "mixed", "first" }), choice({ "tiles", "list" })
local VIEW_WITH_SQUARES = choice({ "tiles", "list", "squares" })

local function words_of(text)
	--: is(text, Optional(String))
	--: returns(List(String))
	local out = {} --: is(out, List(String))
	for word in (text or ""):gmatch("%S+") do out[#out + 1] = word end
	return out
end

-- The filter groups of a kind of list (pdog.list_sorting), by the group's id: the ids of the choices that are on. Not set and []: the group lets everything through.
--: ListFilters = Map(String, declared.Setting(Optional(List(String))))
local function read_list_filters(at, kind)
	--: is(at, At); is(kind, arranging.Kind)
	--: returns(ListFilters)
	local out = {} --: is(out, ListFilters)
	for _, group in ipairs(kind.groups) do
		local ids = {} --: is(ids, List(String))
		for i, one in ipairs(group.choices) do ids[i] = one.id end
		local chosen = list(choice(ids), nil, group.discriminator ~= "text" and 1 or nil) --: is(chosen, declared.ValueType(List(String)))
		local description = group.label .. (group.discriminator == "text" and ": only items with one of these." or ": only items with this. One at most.") .. " []: all items."
		local default = kind.default_filter and kind.default_filter[group.id]
		local setting_of_group = optional(at, "filter_" .. group.id, chosen, description, default and { unset = default } or nil)
		if default and setting_of_group.value == nil then
			local default_ids = {} --: is(default_ids, List(String))
			for id in default:gmatch("%S+") do default_ids[#default_ids + 1] = id end
			setting_of_group.value = default_ids
		end
		out[group.id] = setting_of_group
	end
	return out
end

-- The sort, filter and view of one kind of list. What can be said in each line, and what counts if it isn't, is the kind's data (pdog.list_sorting's Kind).
-- folder_position: nil for a kind without folders.
local ListSettings = {}
ListSettings.__index = ListSettings
function ListSettings.read(at, kind)
	--: is(at, At); is(kind, arranging.Kind)
	--: returns(ListSettings)
	local ids = {} --: is(ids, List(String))
	for i, one in ipairs(kind.parts) do ids[i] = one.id end
	-- A property that people set is a part as well (pdog.property_columns), under a name that only the store knows.
	local function part(among)
		--: is(among, List(String))
		--: returns(declared.ValueType(String))
		local is_among = {} --: is(is_among, Set(String))
		for _, id in ipairs(among) do is_among[id] = true end
		return declared.text({ discriminator = "text", choices = among }, function(text) return is_among[text] == true or text:find("^set_%S+$") ~= nil end, "one of " .. table.concat(among, ", ") .. ", or set_ and the name of a property")
	end
	local parts = list(part(ids)) --: is(parts, declared.ValueType(List(String)))
	local sort, layout, wide, preview_wide = kind.sort, kind.layout, json.parse(kind.layout.preview_wide or ""), 320
	if type(wide) == "number" then preview_wide = wide end
	local folder_position = nil --: is(folder_position, Optional(declared.Setting(String)))
	if kind.has_folders then folder_position = setting(at, "folder_position", FOLDER_POSITION, sort.folders or "mixed", "mixed: folders among files. first: folders before files.") end
	return setmetatable({
		sort_by = setting(at, "sort_by", part(arranging.list_sort_keys(kind, nil)), sort.by or "name", "What the list is sorted by."),
		direction = setting(at, "direction", DIRECTION, sort.direction or "ascending", ""),
		name_order = setting(at, "name_order", NAME_ORDER, sort.names or "natural", "natural: 2 before 10. plain: 10 before 2."),
		folder_position = folder_position,
		filter_words = optional(at, "filter_words", TEXT, kind.words_in and "Only items with these words in the name." or "Only items with these words in any property."),
		filters = read_list_filters(at, kind),
		view = setting(at, "view", kind.squares_by and VIEW_WITH_SQUARES or VIEW, layout.as or "tiles", "tiles: previews with details below the name. list: rows with columns." .. (kind.squares_by and " squares: rectangles sized by what each item contains." or "")),
		columns = setting(at, "columns", parts, words_of(layout.list), "Columns of the list view, after the name."),
		tile_details = setting(at, "tile_details", parts, words_of(layout.tiles), "Details below a tile's name."),
		hover_previews = setting(at, "hover_previews", SWITCH, true, "Show a preview on hover in list view."),
		side_preview = setting(at, "side_preview", SWITCH, layout.preview == "true", "Show a preview of the selected item beside the list."),
		side_preview_width_pixels = setting(at, "side_preview_width_pixels", number(80, 4000), preview_wide, "Width of the side preview, in logical pixels."),
	}, ListSettings)
end

-- By the id of the kind: one table for each kind of list there is.
--: Lists = Map(String, ListSettings)
local function read_lists(at)
	--: is(at, At)
	--: returns(Lists)
	local out = {} --: is(out, Lists)
	for _, kind in ipairs(list_kinds.every) do out[kind.id] = ListSettings.read(section(at, kind.id, kind.label .. "."), kind) end
	return out
end

local TypingHelp = {}
TypingHelp.__index = TypingHelp
function TypingHelp.read(at)
	--: is(at, At)
	--: returns(TypingHelp)
	return setmetatable({
		default = optional(at, "default", SWITCH, "Everything below that isn't set."),
		problem_markers = setting(at, "problem_markers", SWITCH, true, "Mark errors in the text."),
		completion_suggestions = setting(at, "completion_suggestions", SWITCH, true, "Show suggestions while typing."),
		hover_explanations = setting(at, "hover_explanations", SWITCH, true, "Show documentation on hover."),
		replace_text_while_typing = setting(at, "replace_text_while_typing", SWITCH, true, "Replace text while typing, such as :smile: with the emoji."),
	}, TypingHelp)
end

-- The checkers that there are (lua/writing/checkers), by the names of the languages (writing.languages) whose texts they read. Each language is one line.
local CHECKERS = list(choice({ "shellcheck" })) --: is(CHECKERS, declared.ValueType(List(String)))
--: Checkers = Map(String, declared.Setting(List(String)))
local function read_checkers(at)
	--: is(at, At)
	--: returns(Checkers)
	local out = {} --: is(out, Checkers)
	out.bash = setting(at, "bash", CHECKERS, { "shellcheck" }, "Shell scripts. shellcheck: ShellCheck, for sh, bash, dash and ksh.")
	return out
end

local TextChecking = {}
TextChecking.__index = TextChecking
function TextChecking.read(at)
	--: is(at, At)
	--: returns(TextChecking)
	return setmetatable({
		confine_checkers = setting(at, "confine_checkers", SWITCH, true, "Run checkers in bubblewrap: read-only access to the file's folder, no network. Off: they run with your full access. Without bubblewrap, checkers only run when this is off."),
		max_check_seconds = setting(at, "max_check_seconds", number(1, 600), 10, "Time limit for one check."),
		max_output_mebibytes = setting(at, "max_output_mebibytes", number(1, 1024), 16, "Output limit for one check."),
		checkers = read_checkers(section(at, "checkers", "Checkers by language, in the order they run. A checker that isn't installed is skipped.")),
	}, TextChecking)
end

local CodeHelp = {}
CodeHelp.__index = CodeHelp
function CodeHelp.read(at)
	--: is(at, At)
	--: returns(CodeHelp)
	-- One line for each entry of pdog.startup.code_help.
	return setmetatable({
		enabled = setting(at, "enabled", SWITCH, true, "Use the programs below: errors, completion, definitions and uses. Each runs in bubblewrap, with read-only access to the project's folder and no network, from when a file is edited or a definition is looked up until its files are closed."),
		clangd = setting(at, "clangd", SWITCH, true, "clangd, for C and C++."),
		typescript = setting(at, "typescript", SWITCH, true, "tsc of TypeScript 7 or later, for TypeScript and JavaScript."),
		nixd = setting(at, "nixd", SWITCH, true, "nixd, for Nix."),
		pdog_lua = setting(at, "pdog_lua", SWITCH, true, "The type checker of this app's own code, for Lua in a copy of its repository. It runs the copy's own program."),


		max_server_memory_mebibytes = setting(at, "max_server_memory_mebibytes", number(64, 1048576), 4096, "Memory limit for each process of such a program."),
	}, CodeHelp)
end

local TextEditor = {}
TextEditor.__index = TextEditor
function TextEditor.read(at)
	--: is(at, At)
	--: returns(TextEditor)
	return setmetatable({
		line_numbers = optional(at, "line_numbers", SWITCH, "Default: on in code."),
		wrap_lines = setting(at, "wrap_lines", SWITCH, true, "Wrap long lines at the edge of the window."),
		change_markers = setting(at, "change_markers", SWITCH, true, "Mark lines changed since the last Git commit."),
		indent_guides = optional(at, "indent_guides", SWITCH, "Lines that show the indentation. Default: on in code."),
		visible_whitespace = setting(at, "visible_whitespace", SWITCH, false, "Show spaces and tabs."),
		selection_match_highlights = setting(at, "selection_match_highlights", SWITCH, true, "Highlight other occurrences of the selected text."),
		cursor_position = optional(at, "cursor_position", SWITCH, "Show line, column and selection size below the window. Default: on in code."),
		cursor_position_always_visible = setting(at, "cursor_position_always_visible", SWITCH, false, "Show the cursor position always, not only on hover."),
	}, TextEditor)
end

local WindowControls = {}
WindowControls.__index = WindowControls
function WindowControls.read(at)
	--: is(at, At)
	--: returns(WindowControls)
	return setmetatable({
		default = optional(at, "default", SWITCH, "Everything below that isn't set."),
		title = setting(at, "title", SWITCH, true, "The file's name. Notices and prompts are always shown."),
		move_handle = setting(at, "move_handle", SWITCH, true, "The handle for moving the window."),
		copy_path_button = setting(at, "copy_path_button", SWITCH, true, "The button that copies the path."),
		metadata_button = setting(at, "metadata_button", SWITCH, true, "The button that shows the metadata."),
		action_buttons = setting(at, "action_buttons", SWITCH, true, "Buttons for the most used actions."),
		menu_button = setting(at, "menu_button", SWITCH, true, "The menu with all actions."),
		editing_tools = setting(at, "editing_tools", SWITCH, true, "The tools in edit mode, and “Done editing”."),
		unsaved_changes_buttons = setting(at, "unsaved_changes_buttons", SWITCH, true, "“Save”, “Save as…” and “Discard changes” while there are unsaved changes."),
		playback_controls = setting(at, "playback_controls", SWITCH, true, "The playback controls."),
		playback_speed = setting(at, "playback_speed", SWITCH, true, "The playback speed."),
		audio_track = setting(at, "audio_track", SWITCH, true, "The audio track."),
		subtitles = setting(at, "subtitles", SWITCH, true, "The subtitles."),
		list_filter = setting(at, "list_filter", SWITCH, true, "The filter of folders and other lists."),
		table_filter = setting(at, "table_filter", SWITCH, true, "The table filter."),
		sort_order = setting(at, "sort_order", SWITCH, true, "The sort order of folders and tables."),
		list_layout = setting(at, "list_layout", SWITCH, true, "The view switch of folders and other lists: tiles or list."),
	}, WindowControls)
end

local MODES = "fit: scaled to fit inside the window. cover: scaled to fill the window, edges cropped. stretch: stretched to the window. center: original size. tile: repeated. mirrored_tile: repeated, every second copy mirrored. "
	.. "nine_patch: corners keep their size, the rest is stretched. tiled_nine_patch: corners keep their size, the rest is repeated."
local EDGES = "Nine-patch edge widths, in pixels of the image: top, right, bottom, left. Default: the marks of a .9.png file, otherwise a third of the shorter side."
local MODE, FOUR_EDGES = choice(filling.FIT_MODES), list(whole(0, M.MOST_EDGE), 4, 4) --: is(FOUR_EDGES, declared.ValueType(List(Number)))

local Picture = {}
Picture.__index = Picture
function Picture.read(at)
	--: is(at, At)
	--: returns(Picture)
	return setmetatable({
		scaling_mode = setting(at, "scaling_mode", MODE, "fit", MODES),
		nine_patch_edges_pixels = optional(at, "nine_patch_edges_pixels", FOUR_EDGES, EDGES),
	}, Picture)
end

local BackgroundPicture = {}
BackgroundPicture.__index = BackgroundPicture
function BackgroundPicture.read(at)
	--: is(at, At)
	--: returns(BackgroundPicture)
	return setmetatable({
		path = optional(at, "path", TEXT, "Path of the image, absolute or starting with ~/."),
		scaling_mode = setting(at, "scaling_mode", MODE, "cover", MODES),
		scale = setting(at, "scale", number(1 / 64, 32), 1, "Scale of the image in the modes center, tile, mirrored_tile, nine_patch and tiled_nine_patch. 1: original size."),
		nine_patch_edges_pixels = optional(at, "nine_patch_edges_pixels", FOUR_EDGES, EDGES),
	}, BackgroundPicture)
end

local CropTool = {}
CropTool.__index = CropTool
function CropTool.read(at)
	--: is(at, At)
	--: returns(CropTool)
	return setmetatable({
		shade_opacity = setting(at, "shade_opacity", PART, 0.7, "Opacity of the crop_shade color over the cropped-off area. 0: none."),
		outline_scale = setting(at, "outline_scale", number(0, 4), 0, "Width of the outline around the kept area, relative to normal. 0: none."),
	}, CropTool)
end

-- The usual light comes from behind the left shoulder of someone who looks at the front of the scene.
local Model = {}
Model.__index = Model
function Model.read(at)
	--: is(at, At)
	--: returns(Model)
	return setmetatable({
		directional_light_intensity = setting(at, "directional_light_intensity", number(0, 10), 1, "Intensity of the directional light. 0: off."),
		ambient_light_intensity = setting(at, "ambient_light_intensity", number(0, 10), 1, "Intensity of the ambient light."),
		directional_light_azimuth_degrees = setting(at, "directional_light_azimuth_degrees", number(-180, 180), -33.7, "Azimuth of the directional light. 0: from the front of the scene (+z). Positive: from the right. Negative: from the left."),
		directional_light_elevation_degrees = setting(at, "directional_light_elevation_degrees", number(-90, 90), 48, "Elevation of the directional light above the horizon."),
		camera_vertical_field_of_view_degrees = setting(at, "camera_vertical_field_of_view_degrees", number(1, 170), math.floor(cameras.FIELD * 180 / math.pi * 1000 + 0.5) / 1000, "Vertical field of view of the orbit camera."),
		open_at_first_file_camera = setting(at, "open_at_first_file_camera", SWITCH, true, "Open a model at the first camera of its file."),
		supersampling_per_axis = setting(at, "supersampling_per_axis", whole(1, 3), 2, "Antialiasing by supersampling. 1: off. 2: 4 samples per pixel. 3: 9 samples per pixel, slowest."),
	}, Model)
end

-- The usual ones are those of the light color scheme; pdog.default_configuration has the dark ones.
local Colors = {}
Colors.__index = Colors
function Colors.read(at)
	--: is(at, At)
	--: returns(Colors)
	return setmetatable({
		background = setting(at, "background", COLOR, 0xffffffff, "Background."),
		text = setting(at, "text", COLOR, 0xff1d2127, "Text."),
		secondary_text = setting(at, "secondary_text", COLOR, 0xff454c59, "Secondary text."),
		border = setting(at, "border", COLOR, 0xffc3c9d4, "Lines and borders."),
		accent = setting(at, "accent", COLOR, 0xff2f6fde, "Selection and focus."),
		danger = setting(at, "danger", COLOR, 0xffa51219, "Destructive actions."),
		picture_background = optional(at, "picture_background", COLOR, "Behind transparent images and models, if transparent_picture_background is \"color\". Not set: the same as background."),
		crop_shade = setting(at, "crop_shade", COLOR, 0xff000000, "The cropped-off area."),
	}, Colors)
end

local CONTRAST = number(1, 21)
local MinimumTextContrast = {}
MinimumTextContrast.__index = MinimumTextContrast
function MinimumTextContrast.read(at)
	--: is(at, At)
	--: returns(MinimumTextContrast)
	return setmetatable({
		default = optional(at, "default", CONTRAST, "Everything below that isn't set."),
		unblurred_backdrop = setting(at, "unblurred_backdrop", CONTRAST, 4.5, "Where the background isn't blurred."),
		blurred_backdrop = setting(at, "blurred_backdrop", CONTRAST, 3, "Where the background is blurred."),
	}, MinimumTextContrast)
end

local function read_font(at)
	--: is(at, At)
	--: returns(Font)
	return Font.read(at, "font")
end
local function read_code_font(at)
	--: is(at, At)
	--: returns(Font)
	return Font.read(at, "code font")
end

local Stacking = {}
Stacking.__index = Stacking
function Stacking.read(at)
	--: is(at, At)
	--: returns(Stacking)
	return setmetatable({
		needs_readable_background = optional(at, "needs_readable_background", SWITCH, "Whether the window shows text that has to stay readable over other windows. Default: on for folders, text, tables and documents, off for images, videos and 3D models.", { unset = "by view" }),
		opacity_gain = setting(at, "opacity_gain", PART, 0.5, "How much more opaque a window that needs a readable background is while it's over another window. 0: unchanged. 1: opaque."),
		fade_below = setting(at, "fade_below", PART, 0.5, "How much another window of the app fades where a window that needs a readable background is over it. 0: unchanged. 1: hidden there."),
	}, Stacking)
end

-- The states a window can be in, in the order their settings are put over the others: a later one counts more. pdog.appearance_layers applies them.
local STATES = { "unfocused", "over_window" } --: is(STATES, List(String))
M.STATES = STATES
local STATES_ABOUT = { unfocused = "Only while the window isn't focused.", over_window = "Only while the window is over another window." } --: is(STATES_ABOUT, Map(String, String))

local Layer = {}
Layer.__index = Layer
-- is_state: it's the table of a state, which has no states itself.
local function read_layer(at, is_state)
	--: is(at, At); is(is_state, Boolean)
	--: returns(Layer)
	-- The same settings again for each state. Only declared here: they're read where the layers are put together, with the state's table as one more layer.
	if not is_state then for _, state in ipairs(STATES) do read_layer(section(at, state, STATES_ABOUT[state] or ""), true) end end
	return setmetatable({
		font = read_font(section(at, "font", "Text font.")),
		code_font = read_code_font(section(at, "code_font", "Code font. It needn't be monospace.")),
		text_scale = setting(at, "text_scale", number(0.5, 4), 1, "Text size, relative to normal."),
		spacing_scale = setting(at, "spacing_scale", number(0, 4), 1, "Spacing, relative to normal."),
		corner_radius_scale = setting(at, "corner_radius_scale", number(0, 4), 1, "Corner radius, relative to normal. 0: square."),
		text_outline_scale = optional(at, "text_outline_scale", number(0, 4), "Width of the outline around text, relative to normal. 0: none. Default: 1 where the text has too little contrast."),
		click_through_empty_space = setting(at, "click_through_empty_space", SWITCH, false, "Clicks on empty space go to the window behind."),
		edit_on_open = setting(at, "edit_on_open", SWITCH, false, "Open files ready to edit. Otherwise editing begins with Edit or a double click in the text."),
		button_content = setting(at, "button_content", choice({ "icon", "label", "icon_and_label" }), "icon", "What a button with an icon shows. Buttons without an icon always show their label."),
		transparent_picture_background = setting(at, "transparent_picture_background", choice({ "nothing", "color", "checkerboard", "picture" }), "color", "What is behind transparent images. picture: the image in background_picture."),
		opacity = Opacity.read(cascade(at, "opacity", "0: fully transparent, 1: opaque.")),
		backdrop_effects = BackdropEffects.read(cascade(at, "backdrop_effects", "Effects on what is behind translucent windows and menus, such as blur, applied in order.")),
		lists = read_lists(section(at, "lists", "Sort order, filter and view of lists, by kind of list.")),
		typing_help = TypingHelp.read(cascade(at, "typing_help", "Help while editing text.")),
		text_editor = TextEditor.read(section(at, "text_editor", "Text and code.")),
		window_controls = WindowControls.read(cascade(at, "window_controls", "Controls beside windows. Hidden ones stay available in the marking menu, by key and in the search window.")),
		picture = Picture.read(section(at, "picture", "Images in their own windows.")),
		background_picture = BackgroundPicture.read(section(at, "background_picture", "The image behind transparent images, if transparent_picture_background is \"picture\".")),
		crop_tool = CropTool.read(section(at, "crop_tool", "Cropping images.")),
		model = Model.read(section(at, "model", "3D models.")),
		colors = Colors.read(section(at, "colors", "Colors such as #1d2127.")),
		minimum_text_contrast = MinimumTextContrast.read(cascade(at, "minimum_text_contrast", "Text with less contrast than this gets an outline.")),
		stacking = Stacking.read(section(at, "stacking", "Windows over other windows.")),
	}, Layer)
end
function Layer.read(at)
	--: is(at, At)
	--: returns(Layer)
	return read_layer(at, false)
end
M.read_layer = Layer.read

local INTERFACE = { name = "interface", description = "Search, menus and dialogs. Toolbars only take the fonts." } --: is(INTERFACE, Known)

local Appearance = {}
Appearance.__index = Appearance
function Appearance.read(at)
	--: is(at, At)
	--: returns(Appearance)
	local kinds = {} --: is(kinds, List(Known))
	for i, one in ipairs(at.name_suggestions_by_list_name.types or {}) do kinds[i] = one end
	kinds[#kinds + 1] = INTERFACE
	return setmetatable({
		color_scheme = setting(at, "color_scheme", choice({ "system", "dark", "light" }), "system", ""),
		default = Layer.read(section(at, "default", "Everywhere.")),
		light = Layer.read(section(at, "light", "Only with the light color scheme.")),
		dark = Layer.read(section(at, "dark", "Only with the dark color scheme.")),
		by_type = named(at, "by_type", Layer.read, kinds, "By type of file."),
		by_path = named(at, "by_path", Layer.read, {}, "By file or folder, with its path as the name."),
	}, Appearance)
end

-- The rest -------------------------------------------------------------------------------------------------------

local MEBIBYTES = number(1, 16384)
local ModelLimits = {}
ModelLimits.__index = ModelLimits
function ModelLimits.read(at)
	--: is(at, At)
	--: returns(ModelLimits)
	return setmetatable({
		max_reader_memory_mebibytes = setting(at, "max_reader_memory_mebibytes", number(16, 16384), 512, "Memory limit of the process that reads a 3D model."),
		max_read_seconds = setting(at, "max_read_seconds", number(1, 3600), 20, "Time limit for reading a 3D model."),
		max_geometry_mebibytes = setting(at, "max_geometry_mebibytes", MEBIBYTES, 256, "Geometry limit for drawing a 3D model."),
		max_draw_seconds_per_frame = setting(at, "max_draw_seconds_per_frame", number(1, 600), 10, "Time limit for drawing one frame of a 3D model."),
		max_texture_size_pixels = setting(at, "max_texture_size_pixels", whole(1, 8192), 2048, "Longest side of a 3D model's texture. Larger textures are downscaled."),
		max_texture_memory_mebibytes = setting(at, "max_texture_memory_mebibytes", MEBIBYTES, 256, "Memory limit for all textures of a 3D model. Above it, the largest textures are downscaled."),
		max_web_page_geometry_mebibytes = setting(at, "max_web_page_geometry_mebibytes", MEBIBYTES, 64, "Geometry limit for loading a 3D model in a web page. Above it, the page shows an image of the model and offers to load it."),
		max_web_page_texture_memory_mebibytes = setting(at, "max_web_page_texture_memory_mebibytes", MEBIBYTES, 64, "Memory limit for all textures of a 3D model in a web page. Above it, the largest textures are downscaled."),
	}, ModelLimits)
end

-- By the id of a format: a Setting whose value is nil where the size of the file decides.
--: Views = Map(String, declared.Setting(Optional(String)))
local function read_views(at)
	--: is(at, At)
	--: returns(Views)
	local out = {} --: is(out, Views)
	for _, one in ipairs(format_names.formats) do out[one.id] = optional(at, one.id, choice({ "tree", "text" }), one.label .. " files. Default: tree, or text for large files.", { unset = "by size" }) end
	for _, one in ipairs({ { id = "markdown", label = "Markdown" }, { id = "html", label = "HTML" }, { id = "org", label = "Org" }, { id = "rst", label = "reStructuredText" }, { id = "asciidoc", label = "AsciiDoc" } }) do
		out[one.id] = optional(at, one.id, choice({ "formatted", "text" }), one.label .. " files. Default: formatted, or text for very large files.", { unset = "by size" })
	end
	out.board = optional(at, "board", choice({ "board", "text" }), "Excalidraw, tldraw and JSON Canvas files. Default: board.", { unset = "board" })
	out.character_card = optional(at, "character_card", choice({ "card", "file" }), "Character cards, in a PNG or as JSON. card: formatted. Default: as the picture or the JSON.", { unset = "file" })
	out.sillytavern_chat = optional(at, "sillytavern_chat", choice({ "chat", "file" }), "SillyTavern chats (JSON Lines). chat: formatted. Default: as JSON Lines.", { unset = "file" })
	for _, one in ipairs({ { id = "csv", label = "CSV" }, { id = "tsv", label = "TSV" } }) do out[one.id] = optional(at, one.id, choice({ "table", "text" }), one.label .. " files. Default: table.", { unset = "table" }) end
	out.layered_image = optional(at, "layered_image", choice({ "image", "archive" }), "Krita and OpenRaster files. archive: the files in it, as a folder. Default: image.", { unset = "image" })
	out.svg = optional(at, "svg", choice({ "image", "text" }), "SVG files. Default: image.", { unset = "image" })
	out.audio = optional(at, "audio", choice({ "player", "spectrogram" }), "Audio files. Default: player.", { unset = "player" })
	return out
end

--: Switches = Map(String, declared.Setting(Boolean))
local function read_formats(at)
	--: is(at, At)
	--: returns(Switches)
	optional(at, "default", SWITCH, "Every format below that isn't set.")
	local out = {} --: is(out, Switches)
	for _, one in ipairs(format_names.formats) do out[one.id] = setting(at, one.id, SWITCH, true, one.label .. " files.") end
	return out
end

local JsonSchemas = {}
JsonSchemas.__index = JsonSchemas
function JsonSchemas.read(at)
	--: is(at, At)
	--: returns(JsonSchemas)
	return setmetatable({
		enabled_by_format = read_formats(cascade(at, "enabled_by_format", "Whether data files are validated against JSON Schemas, by format.")),
		by_file_name = entries(at, "by_file_name", TEXT, {}, "File name or pattern such as *.app.json, and the URL or path of its schema, or none."),
	}, JsonSchemas)
end

local WebAccess = {}
WebAccess.__index = WebAccess
function WebAccess.read(at)
	--: is(at, At)
	--: returns(WebAccess)
	local block = setting(at, "block", web_rules.BLOCKED, {}, "Never loaded, even if “allow” matches. An error in it blocks everything until it's fixed.")
	local allow = setting(at, "allow", web_rules.ALLOWED, {}, "Loaded from the web without asking, such as images in a document. An empty entry, {}: everything.")
	-- What isn't known may be a misspelled `block`.
	if declared.has_mistake(at, "everything is blocked until this is fixed") then
		local matches_everything = { {} } --: is(matches_everything, List(web_rules.Rule))
		block.value = matches_everything
	end
	return setmetatable({ allow = allow, block = block }, WebAccess)
end

local ClipboardHistory = {}
ClipboardHistory.__index = ClipboardHistory
function ClipboardHistory.read(at)
	--: is(at, At)
	--: returns(ClipboardHistory)
	return setmetatable({
		enabled = setting(at, "enabled", SWITCH, true, "Remember what is copied."),
		record_other_programs = setting(at, "record_other_programs", SWITCH, true, "Also what is copied in other apps."),
		excluded_programs = setting(at, "excluded_programs", TEXTS, {}, "IDs of apps whose clipboard items are never remembered, such as org.keepassxc.KeePassXC."),
		max_format_mebibytes = setting(at, "max_format_mebibytes", number(0, 65536), 64, "Larger items aren't remembered."),
		max_total_mebibytes = setting(at, "max_total_mebibytes", number(0, 1048576), 2048, "Above this, the oldest items are deleted."),
		rules = setting(at, "rules", list(clipboard_kind.KIND), clipboard_kind.USUAL, "What is remembered, and for how long. The first matching rule applies. Replaces the default rules."),
	}, ClipboardHistory)
end
--: extends(ClipboardHistory, clipboard_rules.History)

local Sharing = {}
Sharing.__index = Sharing
function Sharing.read(at)
	--: is(at, At)
	--: returns(Sharing)
	return setmetatable({
		enabled = setting(at, "enabled", SWITCH, false, "Share files and folders with browsers on other devices."),
		listen_addresses = setting(at, "listen_addresses", TEXTS, { "localhost" }, "Addresses to listen on: localhost, 0.0.0.0 for all networks, an IP address, or the path of a socket."),
		-- One that no known service has, and always the same, so that a link stays good after a new start. Browsers keep what they are connected by for each port.
		port = setting(at, "port", whole(0, 65535), 8427, ""),
		public_addresses = setting(at, "public_addresses", TEXTS, {}, "URLs under which a proxy makes this computer reachable, such as https://example.org."),
		allow_changes_without_encryption = setting(at, "allow_changes_without_encryption", SWITCH, false, "Let devices change files over an unencrypted connection."),
		keep_previous_versions = setting(at, "keep_previous_versions", SWITCH, true, "Move the previous version to the trash when a device changes a file."),
	}, Sharing)
end

local IndexedFolder = {}
IndexedFolder.__index = IndexedFolder
function IndexedFolder.read(at)
	--: is(at, At)
	--: returns(IndexedFolder)
	return setmetatable({
		allow_readable_copy = setting(at, "allow_readable_copy", SWITCH, false, "Index the folder although it's encrypted, removable or on another computer. The index holds a readable copy of its text."),
		paused = setting(at, "paused", SWITCH, false, ""),
	}, IndexedFolder)
end

-- Files that usually have passwords or keys.
local PRIVATE = { "id_rsa", "id_dsa", "id_ecdsa", "id_ed25519", "*.pem", "*.key", "*.ppk", "*.p12", "*.pfx", "*.jks", "*.keystore", "*.kdbx", "*.env", ".env*", "secrets.{json,yaml,yml,toml,ini,txt}", "credentials", "credentials.{json,yaml,yml,toml,ini}", "*.tfstate", ".netrc", ".pgpass", ".htpasswd" }

local SearchIndex = {}
SearchIndex.__index = SearchIndex
function SearchIndex.read(at)
	--: is(at, At)
	--: returns(SearchIndex)
	return setmetatable({
		index_after_first_search = setting(at, "index_after_first_search", SWITCH, false, "Index a folder after the first search in it, unless it's encrypted, removable or on another computer."),
		excluded_file_names = setting(at, "excluded_file_names", TEXTS, PRIVATE, "Names and patterns of files that are never indexed. Default: files that usually hold passwords or keys."),
		folders = named(at, "folders", IndexedFolder.read, {}, "Indexed folders, with the path as the name."),
	}, SearchIndex)
end

local Notebook = {}
Notebook.__index = Notebook
function Notebook.read(at)
	--: is(at, At)
	--: returns(Notebook)
	return setmetatable({
		format = setting(at, "format", choice({ "obsidian", "logseq", "org" }), "obsidian", "obsidian: Markdown files."),
		journal_title_format = optional(at, "journal_title_format", TEXT, "Logseq: format of a journal page's title."),
		journal_file_name_format = optional(at, "journal_file_name_format", TEXT, "Logseq: format of a journal file's name."),
		journal_folder = optional(at, "journal_folder", TEXT, "Logseq: the journals folder."),
	}, Notebook)
end

local SavedServer = {}
SavedServer.__index = SavedServer
function SavedServer.read(at)
	--: is(at, At)
	--: returns(SavedServer)
	return setmetatable({
		address = setting(at, "address", TEXT, "", "Address of the folder, such as sftp://user@host/path. Passwords are never kept here."),
	}, SavedServer)
end

local Magnifier = {}
Magnifier.__index = Magnifier
function Magnifier.read(at)
	--: is(at, At)
	--: returns(Magnifier)
	return setmetatable({
		initial_magnification = setting(at, "initial_magnification", number(1, 64), 2, "Magnification when it's opened, relative to the content around it."),
		max_magnification = setting(at, "max_magnification", number(1, 64), 16, "Largest magnification, relative to the content around it. The smallest is 1."),
		magnification_step = setting(at, "magnification_step", number(1.01, 4), 1.25, "Factor per step of the wheel or press of a button."),
	}, Magnifier)
end

local Sound = {}
Sound.__index = Sound
function Sound.read(at)
	--: is(at, At)
	--: returns(Sound)
	return setmetatable({
		master_volume_percent = setting(at, "master_volume_percent", whole(0, 100), 100, "Scales everything the app plays. The system's volume isn't changed."),
		default_volume_percent = setting(at, "default_volume_percent", whole(0, 100), 100, "Volume of a video or sound that is opened for the first time."),
		after_playing = setting(at, "after_playing", choice({ "stop", "next", "repeat" }), "stop", "After an audio file played in a folder ends. next: the folder's next audio file plays. repeat: the same file plays again."),
		while_windows_hidden = setting(at, "while_windows_hidden", choice({ "play", "pause" }), "play", "Audio and video while “Hide all windows” has the windows hidden. pause: what plays is paused, and plays again when the windows are shown."),
		visualization = setting(at, "visualization", choice({ "spectrum", "oscilloscope", "none" }), "spectrum", "What moves with the audio that plays. none: nothing is computed."),
		spectrum_shape = setting(at, "spectrum_shape", choice({ "smooth", "bars" }), "smooth", "Form of the spectrum. smooth: one curve through the heights of the bars."),
		max_waveform_cache_mebibytes = setting(at, "max_waveform_cache_mebibytes", number(0, 65536), 128, "Disk space limit for the waveforms kept of audio files. Above it, the least recently used are deleted. 0: none are kept."),
		spectrum_bars = setting(at, "spectrum_bars", whole(4, 128), 24, "Number of bars of the spectrum."),
		spectrum_scale = setting(at, "spectrum_scale", choice({ "log", "mel" }), "log", "Frequency scale of the spectrum, 40 Hz–16 kHz."),
		spectrum_fall_ms = setting(at, "spectrum_fall_ms", whole(0, 5000), 500, "Time a bar of the spectrum takes to fall from the top, in milliseconds. 0: bars don't fall slowly."),
		spectrum_hold_ms = setting(at, "spectrum_hold_ms", whole(0, 5000), 700, "Time a peak mark of the spectrum stays before it falls, in milliseconds."),
		spectrogram_scale = setting(at, "spectrogram_scale", choice({ "log", "mel", "linear" }), "log", "Frequency scale of the spectrogram, up to half the sample rate. log: from 40 Hz."),
		spectrogram_colors = setting(at, "spectrogram_colors", choice({ "magma", "viridis", "gray" }), "magma", "Color map of the spectrogram, from −120 dB to 0 dB."),
	}, Sound)
end

local KeySounds = {}
KeySounds.__index = KeySounds
function KeySounds.read(at)
	--: is(at, At)
	--: returns(KeySounds)
	return setmetatable({
		play_key_sounds_in_all_apps = setting(at, "play_key_sounds_in_all_apps", SWITCH, false, "Play the sound pack while any app has the keyboard. Needs the key sound service (docs/key_sounds.md)."),
		key_sound_pack_folder = setting(at, "key_sound_pack_folder", TEXT, "", "Folder of the Mechvibes sound pack, absolute or starting with ~/."),
		key_sound_volume_percent = setting(at, "key_sound_volume_percent", whole(0, 100), 100, "Volume of the key sounds."),
		play_random_key_sounds = setting(at, "play_random_key_sounds", SWITCH, false, "Each key press plays a random one of the pack's key sounds, so that a recording of the sound doesn't show which key was pressed."),
	}, KeySounds)
end

local OPENS_IN = { "same_tab", "new_tab", "new_window" } --: is(OPENS_IN, List(String))
local Tabs = {}
Tabs.__index = Tabs
function Tabs.read(at)
	--: is(at, At)
	--: returns(Tabs)
	return setmetatable({
		open_folder_in = setting(at, "open_folder_in", choice(OPENS_IN), "same_tab", "Where a folder opens from another window. same_tab: in its place, with Back leading there again."),
		open_file_in = setting(at, "open_file_in", choice(OPENS_IN), "new_window", "Where a file opens from a folder. same_tab: in the folder's place, with Back leading there again."),
		strip_position = setting(at, "strip_position", choice({ "below_controls", "above_controls" }), "below_controls", "Where the tab strip is: between the window and the controls above it, or above those."),
	}, Tabs)
end

local Desktop = {}
Desktop.__index = Desktop
function Desktop.read(at)
	--: is(at, At)
	--: returns(Desktop)
	return setmetatable({
		keep_running_without_windows = setting(at, "keep_running_without_windows", SWITCH, false, "Keep running after the last window is closed."),
		accept_drops_on_desktop = setting(at, "accept_drops_on_desktop", SWITCH, false, "Open files dropped on the desktop. Clicks on the desktop then don't reach other apps."),
		global_search_shortcut = setting(at, "global_search_shortcut", SWITCH, false, "Ask the desktop for a global shortcut that opens the search window."),
		tray_icon = setting(at, "tray_icon", SWITCH, true, "An icon in the tray while the app runs. Not every desktop has a tray: GNOME needs an extension for it."),

		controls_beside_windows = setting(at, "controls_beside_windows", choice({ "by_desktop", "popups", "part_of_window" }), "by_desktop", "Controls beside a window. popups: popups; some desktops draw them above all windows. part_of_window: part of a floating window, stacked with it; needs a desktop that reports window positions. by_desktop: part_of_window on Sway, popups elsewhere. On X11, they are always popups."),
		global_shortcuts = setting(at, "global_shortcuts", TEXTS, {}, "Actions that get a global shortcut from the desktop, such as [\"shelf\", \"capture_screen\"]. On a desktop without global shortcuts, bind a key to a command such as: pdog do shelf"),
	}, Desktop)
end

local Notifications = {}
Notifications.__index = Notifications
function Notifications.read(at)
	--: is(at, At)
	--: returns(Notifications)
	return setmetatable({
		show_from_other_programs = setting(at, "show_from_other_programs", SWITCH, false, "Show the notifications of other programs, instead of the program that the desktop has for it."),
		phone_server = setting(at, "phone_server", TEXT, "", "URL of an ntfy server that passes notifications on to the phone. Whoever runs it can read them."),
		phone_topic = setting(at, "phone_topic", TEXT, "", "The topic that the ntfy app on the phone is subscribed to. Without access control on the server, whoever knows its name can read it."),
		phone_access_token_file = setting(at, "phone_access_token_file", TEXT, "", "Path of a file with the access token of the topic, if it needs one. Passwords are never kept here."),
		phone_sources = setting(at, "phone_sources", list(choice({ "questions", "other_programs" })), {}, "Which notifications go to the phone, too. questions: what a program asks through this app. other_programs: those that show_from_other_programs is about."),
		show_from_phone = setting(at, "show_from_phone", SWITCH, false, "Show here, too, what others send to the topic of the phone."),
	}, Notifications)
end

local NOTATIONS, SHOWN = {}, {} --: is(NOTATIONS, List(String)); is(SHOWN, List(String))
for i, one in ipairs(notations.all_notations) do NOTATIONS[i], SHOWN[i] = one.id, one.id .. ": " .. one.label end

local ExtensionSettings = {}
ExtensionSettings.__index = ExtensionSettings
function ExtensionSettings.read(at)
	--: is(at, At)
	--: returns(ExtensionSettings)
	return setmetatable({
		check_for_extension_updates_daily = setting(at, "check_for_extension_updates_daily", SWITCH, false, "Check for extension updates once a day. This sends the list of your extensions to their marketplaces. Updates are marked in the Extensions list and not installed."),
	}, ExtensionSettings)
end

local LAYER_KIND = declared.text({ discriminator = "text", choices = cascades.DEFAULT_SETTINGS_LAYER_ORDER }, function(text)
	for _, layer_kind in ipairs(cascades.DEFAULT_SETTINGS_LAYER_ORDER) do if text == layer_kind then return true end end
	return cascades.preset_name_from_layer_kind(text) ~= nil
end, "one of " .. table.concat(cascades.DEFAULT_SETTINGS_LAYER_ORDER, ", ") .. ", or preset: and the name of a preset")
local LAYER_KINDS = list(LAYER_KIND) --: is(LAYER_KINDS, declared.ValueType(List(String)))
local NO_TEXTS = {} --: is(NO_TEXTS, List(String))

-- The settings outside of `appearance` that can be different for a type of file, a file or a folder.
local SettingsOfThing = {}
SettingsOfThing.__index = SettingsOfThing
function SettingsOfThing.read(at)
	--: is(at, At)
	--: returns(SettingsOfThing)
	return setmetatable({
		enabled_presets = setting(at, "enabled_presets", TEXTS, NO_TEXTS, "Names of presets that are on here, the one that counts most first. Lists in other layers add to it."),
		disabled_presets = setting(at, "disabled_presets", TEXTS, NO_TEXTS, "Names of presets that are off here, even if a layer that counts less turns them on."),
		window_main_row_controls = entries(at, "window_main_row_controls", TEXTS, at.name_suggestions_by_list_name.types or {}, "Controls in the main row of a window, in order, by type of file, such as picture = [\"previous_item\", \"next_item\", \"edit\"]. An empty list leaves the row empty. Default: the built-in controls."),
	}, SettingsOfThing)
end
M.read_settings_of_thing = SettingsOfThing.read

local Settings = {}
Settings.__index = Settings
-- is_preset: it's the table of a preset, which has no presets itself.
local function read_settings(at, is_preset)
	--: is(at, At); is(is_preset, Boolean)
	--: returns(Settings)
	if not is_preset then named(at, "presets", function(preset_at) return read_settings(preset_at, true) end, {}, "Settings to turn on and off together, by the name of the preset. Each can have all settings. enabled_presets turns them on.") end
	local of_thing, types = SettingsOfThing.read(at), at.name_suggestions_by_list_name.types or {}
	local cards = { "none", "auto" } --: is(cards, List(String))
	for _, one in ipairs(at.name_suggestions_by_list_name.graphics_cards or {}) do cards[#cards + 1] = one.name end
	local card = declared.text({ discriminator = "text", choices = cards }, function(text) return text == "none" or text == "auto" or text:find("^%x%x%x%x:%x%x%x%x$") ~= nil end, "\"none\", \"auto\" or a PCI ID such as \"1002:744c\"")
	local commands = at.name_suggestions_by_list_name.commands or {}
	return setmetatable({
		graphics_card = setting(at, "graphics_card", card, "auto", "GPU that draws windows. none: the CPU draws them. auto: the GPU that the desktop uses. Or the PCI ID of a GPU."),
		color_notation = setting(at, "color_notation", choice(NOTATIONS), notations.by_id(nil).id, "Notation of picked colors: " .. table.concat(SHOWN, ", ") .. "."),
		model_limits = ModelLimits.read(section(at, "model_limits", "Limits for 3D models.")),
		notify_connected_drives = setting(at, "notify_connected_drives", SWITCH, true, "Show a notice when a removable drive is connected."),
		live_list_interval_seconds = setting(at, "live_list_interval_seconds", number(0.5, 60), 2, "How often a list that measures, such as the running programs, looks again while it's open, in seconds."),
		most_files_read_to_sort = setting(at, "most_files_read_to_sort", whole(0, 10000000), 5000, "Sorting a folder by something that is inside its files, such as length, reads them. More files than this are only read when asked: “Read all”."),
		max_thumbnails_megabytes = setting(at, "max_thumbnails_megabytes", number(0, 1048576), 500, "Thumbnails of images and videos kept on the disk. Above this, those not viewed for the longest are deleted. 0: none are kept."),
		max_drag_preview_megabytes = setting(at, "max_drag_preview_megabytes", number(0, 512), 16, "Largest image that is previewed in a folder while it's dragged from another app. 0: never."),
		edited_jpeg_quality = optional(at, "edited_jpeg_quality", whole(1, 100), "Quality of an edited JPEG that has to be re-encoded, such as after cropping its left or top edge. 100: best, largest.", { unset = "as the file" }),
		most_conversions_at_once = optional(at, "most_conversions_at_once", whole(1, 64), "How many images are converted at a time when several are. Nothing in the app converts several yet, so this has no effect.", { unset = "by free processor cores and memory" }),
		appearance = Appearance.read(section(at, "appearance", "Colors, fonts, transparency and views. by_type overrides default, and by_path overrides by_type. In each, unfocused and over_window hold the same settings for windows in that state, and override all of the others.")),
		default_view = read_views(section(at, "default_view", "How files open, by format.")),
		json_schemas = JsonSchemas.read(section(at, "json_schemas", "JSON Schemas of data files (JSON, YAML, TOML and similar).")),
		web_access = WebAccess.read(section(at, "web_access", "Loading from the web. A server that is asked learns when a file is opened and this computer's IP address.")),
		text_checking = TextChecking.read(section(at, "text_checking", "Installed programs that check a text while it's open, such as ShellCheck.")),
		code_help = CodeHelp.read(section(at, "code_help", "Installed programs that know a programming language, such as clangd.")),
		clipboard_history = ClipboardHistory.read(section(at, "clipboard_history", "Clipboard history.")),
		extensions = ExtensionSettings.read(section(at, "extensions", "Extensions of other apps.")),
		sharing = Sharing.read(section(at, "sharing", "Sharing with other devices.")),
		search_index = SearchIndex.read(section(at, "search_index", "Search in file contents.")),
		notebooks = named(at, "notebooks", Notebook.read, {}, "Folders with notes, with the path as the name."),
		saved_servers = named(at, "saved_servers", SavedServer.read, {}, "Folders on servers that the search window offers, with the name as shown."),
		sound = Sound.read(section(at, "sound", "Volume of videos and sounds.")),
		key_sounds = KeySounds.read(section(at, "key_sounds", "Sounds of a mechanical keyboard while typing in any app. An administrator can lock these settings.")),
		magnifier = Magnifier.read(section(at, "magnifier", "The magnifier.")),
		desktop = Desktop.read(section(at, "desktop", "The desktop around the windows.")),
		notifications = Notifications.read(section(at, "notifications", "Where notifications are shown.")),
		tabs = Tabs.read(section(at, "tabs", "Tabs: several files and folders in one window.")),
		layer_order = setting(at, "layer_order", LAYER_KINDS, cascades.DEFAULT_SETTINGS_LAYER_ORDER, "Which settings count more, the first most: those of a tab, of this device, for a file or folder (path), for its type, or for everything. preset:NAME places a preset; without that, it's right above where it was turned on. What isn't named counts less, in the usual order."),
		enabled_presets = of_thing.enabled_presets,
		disabled_presets = of_thing.disabled_presets,
		window_main_row_controls = of_thing.window_main_row_controls,
		by_type = named(at, "by_type", SettingsOfThing.read, types, "Presets and the main row of windows by type of file. The appearance by type is in appearance.by_type."),
		by_path = named(at, "by_path", SettingsOfThing.read, {}, "Presets and the main row of windows by file or folder. Their appearance is in appearance.by_path."),
		key_bindings = entries(at, "key_bindings", TEXTS, commands, "Keys by command, such as [\"ctrl+shift+z\"]. An empty list removes them. Default: the built-in keys. A command can have arguments: \"set_property name=rating value=5\"."),
		pointer_bindings = entries(at, "pointer_bindings", TEXTS, commands, "The same for pointer inputs, such as [\"right:down\"]."),
	}, Settings)
end
function Settings.read(at)
	--: is(at, At)
	--: returns(Settings)
	return read_settings(at, false)
end
M.read = Settings.read
M.NONE = declared.read(Settings.read, {}, {}, nil, nil) --: is(M.NONE, Settings)

return M
