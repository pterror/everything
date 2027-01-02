-- What a look (pdog.appearance) means for each thing that is drawn: its sheets and colors.
--
--   seen.new(look, is_blurred, least, font, code_font, is_opacity_set, is_readable) -> Seen. is_readable: the window shows text that has to stay readable over other windows; it's the Seen's `readable`. fade_below: how much of the program's windows under such a window is taken away, 0 to 1. look: a Layer of pdog.settings_schema. least: how opaque windows are at least, or nil. The fonts are those of the look. is_blurred: the desktop blurs what is behind the program's own windows, so less is needed to read what is on them
--     Seen: folder(size, wides, is_beside), text(size), data(size), table(size): sheets for things, or letters, of that size. cells: the colors of the cells of a table. unknown, palette, sharing: sheets. picture(behind): "nothing", "color" or "checkerboard"; behind: which of them the look says
--       through: whether clicks on what is empty in the window go to what is behind it. lists: the sort, filter and layout of each kind of list, by the kind's id, as pdog.list_sorting has them. help: what is shown by itself while typing
--       marking, panel: the colors of the marking menu, and of what opens over the content. backdrop: what is done to what lies behind the surfaces
--       colors: of what is drawn without a sheet: the marking menu and the controls. line: of the edge of a window. round: how round, in logical pixels: window, control. window: how opaque it is
--       seen_in(size): the rule for a small picture without a shape of its own, in a folder with things of that size, which is in one with the rule "middle_rounded". checkers: the colors of M.CHECKERS
--
-- Everything is as opaque as the look says, down to nothing. Where letters could then have less contrast than the look wants, something of the paper's color is around them, and what is chosen is opaque, with a line around it (ui.highlight).
local choices = require("text.font_choice")
local code_colors = require("ui.code_colors")
local declared_settings = require("pdog.settings_schema")
local effects = require("backdrop.effects")
local highlights = require("ui.highlight")
local kinds = require("backdrop.effect_interface")
local lay_types = require("ui.layouts.layout_interface")
local lays = require("ui.layout_styles")
local looks = require("ui.style_sheets")
local grid_shown = require("ui.grid_view")
local markings = require("ui.marking_menu")

local M = {}

local color = looks.create_color
-- How far what is around letters goes, in parts of their size; times the look's own.
local HALO = 0.14
local floor, max, min = math.floor, math.max, math.min

-- As ui.field_help has it, which isn't for pages.
--: TextAssistanceSettings = { problems = Boolean, completion = Boolean, explanations = Boolean, replace_text_while_typing = Boolean }
-- What is done to what lies behind each surface; empty where nothing of it is seen.
--: Backdrop = { window = List(kinds.Effect), finder = List(kinds.Effect), menu = List(kinds.Effect), marking = List(kinds.Effect), panel = List(kinds.Effect) }
-- What is behind a transparent picture, if that is another one. file: its path as in the settings. mode: of ui.object_fit. insets: top, right, bottom, left
--: Background = { file = String, mode = String, scale = Number, insets = Optional(List(Number)) }
-- What the settings say of one kind of list: pdog.list_sorting's Sort, Filter and Layout, each whole.
--: ListLook = {
--:   sort = Map(String, String),
--:   filter = Map(String, String),
--:   layout = Map(String, String),
--: }
-- For a document that lua/pages draws. The sheet is for what is around it. raised: behind code and headings of tables. letters: a factor for their size. own_paper: how opaque the background is that a document brings along itself, 0 to 1: all of it, unless the settings say how opaque windows are.
--: Document = { sheet = looks.StyleSheet, ink = Number, pale = Number, line = Number, accent = Number, raised = Number, letters = Number, own_paper = Number, halo = Optional({ color = Number, wide = Number }) }
-- opaque: the colors of a control that lies over other text.
-- edit_on_open: whether editing is on as soon as it's opened.
--: Theme = { readable = Boolean, fade_below = Number, edit_on_open = Boolean, picture_background = Optional(Number), opaque = markings.ControlColors, background = Optional(Background), picture_mode = String, insets = Optional(List(Number)), document = Document, search = Function({ Number }, { looks.StyleSheet }), folder = Function({ Number, Optional(List(Number)), Boolean, Boolean, Number }, { looks.StyleSheet }), data = Function({ Number }, { looks.StyleSheet }), text = Function({ Number }, { looks.StyleSheet }), table = Function({ Number }, { looks.StyleSheet }), cells = grid_shown.Colors, unknown = looks.StyleSheet, font_file = looks.StyleSheet, palette = looks.StyleSheet, sharing = looks.StyleSheet, settings_of_item = looks.StyleSheet, picture = Function({ String, Optional(Number) }, { looks.StyleSheet }), behind = String, through = Boolean, lists = Map(String, ListLook), help = TextAssistanceSettings, editor = declared_settings.TextEditor, hides = Function({ String }, { Boolean }), button_content = Optional(String), model = declared_settings.Model, font = Optional(choices.FontChoice), code_font = Optional(choices.FontChoice), colors = markings.ControlColors, marking = markings.ControlColors, panel = markings.ControlColors, backdrop = Backdrop, marking_opacity = Number, panel_opacity = Number, line = Number, corner_radii_px = { window = Number, control = Number }, window = Number, seen_in = Function({ Number }, { looks.StyleRule }), checkers = { one = Number, other = Number } }
--: extends(Theme, markings.ButtonAppearance)

-- How large a thing in a folder is, in heights of the text.
M.SIDE = 8
-- The picture of a sheet that has two by two squares of a checkerboard; how wide one is, in heights of the text.
M.CHECKERS = "checkers"
local SQUARE = 0.5
-- Logical pixels, and heights of the text for what is in a list; times the look's own.
local WINDOW, CONTROL, ITEM, INNER = 9, 6, 0.5, 0.25
-- The small picture before a name in a list, in heights of the text.
local ICON = 1.5
-- How wide the names of a list are at least, before its columns go below them.
local NAME = 11

-- Colors -----------------------------------------------------------------------------------------------------

local function parts(value)
	--: is(value, Number)
	--: returns(Number, Number, Number)
	return floor(value / 2 ^ 16) % 256, floor(value / 2 ^ 8) % 256, value % 256
end
-- That part of one, and the rest of the other.
local function mixed(one, other, part)
	--: is(one, Number); is(other, Number); is(part, Number)
	--: returns(Number)
	local r, g, b = parts(one)
	local x, y, z = parts(other)
	local function mix(p, q)
		--: is(p, Number); is(q, Number)
		--: returns(Number)
		return floor(p * part + q * (1 - part) + 0.5)
	end
	return 0xff000000 + mix(r, x) * 2 ^ 16 + mix(g, y) * 2 ^ 8 + mix(b, z)
end
local function thin(value, part)
	--: is(value, Number); is(part, Number)
	--: returns(Number)
	return floor(255 * part + 0.5) * 2 ^ 24 + value % 2 ^ 24
end

local contrast = highlights.compute_contrast

-- The darkest and the lightest that can be behind.
local BEHIND = { 0xff000000, 0xffffffff } --: is(BEHIND, List(Number))
-- What is marked has this much of another color over it: under the pointer, and chosen.
local OVER, SOFT = 0.07, 0.24

-- The least contrast of ink with paper of that opacity, also where it's marked.
local function worst(ink, paper, opacity, mark)
	--: is(ink, Number); is(paper, Number); is(opacity, Number); is(mark, Number)
	--: returns(Number)
	local least = 21
	for _, behind in ipairs(BEHIND) do
		local ground = mixed(paper, behind, opacity)
		least = min(least, contrast(ink, ground), contrast(ink, mixed(mark, ground, SOFT)))
	end
	return least
end


-- Sheets -------------------------------------------------------------------------------------------------------

-- Whether the settings hide what stands beside a window with this id (pdog.default_configuration's `beside`, and the choosers and toolbars of ways).
local function hidden_by(controls)
	--: is(controls, declared_settings.WindowControls)
	--: returns(Function({ String }, { Boolean }))
	local shows = {
		name = controls.title.value, handle = controls.move_handle.value, copy_path = controls.copy_path_button.value, info = controls.metadata_button.value, actions = controls.action_buttons.value, more = controls.menu_button.value,
		tools = controls.editing_tools.value, changes = controls.unsaved_changes_buttons.value, player = controls.playback_controls.value, speed = controls.playback_speed.value, sound_track = controls.audio_track.value,
		subtitles = controls.subtitles.value, filter = controls.list_filter.value, filter_rows = controls.table_filter.value, sort = controls.sort_order.value, layout = controls.list_layout.value,
	} --: is(shows, Map(String, Boolean))
	return function(id) return shows[id] == false end
end

-- The settings of each kind of list as pdog.list_sorting has them, by the kind's id.
local function arranged(look)
	--: is(look, declared_settings.Layer)
	--: returns(Map(String, ListLook))
	local out = {} --: is(out, Map(String, ListLook))
	for id, list in pairs(look.lists) do
		local filter, text, position = {}, list.filter_words.value, list.folder_position --: is(filter, Map(String, String))
		if text and text ~= "" then filter.text = text end
		for group, one in pairs(list.filters) do
			local chosen = one.value
			if chosen and #chosen > 0 then filter[group] = table.concat(chosen, " ") end
		end
		out[id] = { sort = { by = list.sort_by.value, direction = list.direction.value, names = list.name_order.value, folders = position and position.value or "mixed" }, filter = filter,
			layout = { as = list.view.value, tiles = table.concat(list.tile_details.value, " "), list = table.concat(list.columns.value, " "), hover = tostring(list.hover_previews.value), preview = tostring(list.side_preview.value), preview_wide = tostring(list.side_preview_width_pixels.value) } }
	end
	return out
end

function M.new(look, is_blurred, least, font, code_font, is_opacity_set, is_readable)
	--: is(look, declared_settings.Layer); is(is_blurred, Boolean); is(least, Optional(Number)); is(font, choices.FontChoice); is(code_font, choices.FontChoice); is(is_opacity_set, Boolean); is(is_readable, Boolean)
	--: returns(Theme)
	local colors, scale = look.colors, look.background_picture.scale.value
	local path = look.background_picture.path.value
	local background = path and path ~= "" and { file = path, mode = look.background_picture.scaling_mode.value, scale = scale, insets = look.background_picture.nine_patch_edges_pixels.value } or nil --: is(background, Optional(Background))
	local paper, ink, pale, line, accent = colors.background.value, colors.text.value, colors.secondary_text.value, colors.border.value, colors.accent.value
	local letters, round, space, outlined = look.text_scale.value, look.corner_radius_scale.value, look.spacing_scale.value, look.text_outline_scale.value
	local opacity_of = look.opacity
	local window, finder, menu, marking, panel = max(opacity_of.window.value, least or 0), opacity_of.search_window.value, opacity_of.menu.value, opacity_of.marking_menu.value, opacity_of.panel.value
	local small, edge = max(opacity_of.folder_item.value, least or 0), opacity_of.border.value
	-- What is done to what lies behind each surface. Nothing is seen of it through an opaque one. If the settings don't say, windows are blurred, unless nothing at all is behind the letters.
	local under = look.backdrop_effects
	local function under_window(done, opacity)
		--: is(done, Optional(List(kinds.Effect))); is(opacity, Number)
		--: returns(List(kinds.Effect))
		return opacity >= 1 and {} or done or opacity > 0 and effects.get_default_effects() or {}
	end
	local backdrop = { window = under_window(under.window.value, window), finder = under_window(under.search_window.value, finder), menu = menu < 1 and under.menu.value or {}, marking = marking < 1 and under.marking_menu.value or {},
		panel = panel < 1 and under.panel.value or {} } --: is(backdrop, Backdrop)
	-- Whether so little paper is behind the letters that what is behind a window decides how they are seen.
	local function is_clear(opacity, done)
		--: is(opacity, Number); is(done, List(kinds.Effect))
		--: returns(Boolean)
		local contrasts = look.minimum_text_contrast
		local wanted = is_blurred and effects.is_blurred(done) and contrasts.blurred_backdrop.value or contrasts.unblurred_backdrop.value
		return min(worst(ink, paper, opacity, accent), worst(pale, paper, opacity, accent)) < wanted
	end
	local function halo_at(opacity, done)
		--: is(opacity, Number); is(done, List(kinds.Effect))
		--: returns(Number)
		return outlined or is_clear(opacity, done) and 1 or 0
	end
	-- What marks something: under the pointer, and chosen. Without a paper it has to be seen over anything.
	local function marks_at(halo)
		--: is(halo, Number)
		--: returns(looks.Color, looks.Color, Optional(List(looks.Shadow)))
		if halo == 0 then return color("soft", thin(accent, SOFT)), color("over", thin(ink, OVER)), nil end
		return color("soft", thin(accent, 0.45)), color("over", thin(accent, 0.2)), { { offset_x_rem = 0, offset_y_rem = 0, blur_radius_rem = 0, spread_rem = 0.0625, color = color("around", paper) } }
	end
	local window_halo, finder_halo = halo_at(min(window, small), backdrop.window), halo_at(finder, backdrop.finder)
	-- What is selected has to be recognized over anything there, and by more than an edge of the paper's color, which can be behind it just as well.
	local window_clear, finder_clear = is_clear(min(window, small), backdrop.window), is_clear(finder, backdrop.finder)
	local selected = highlights.create_highlight(ink, paper, accent)
	local selected_line = color("selected-line", selected.outline_color)
	local function chosen_at(clear, soft)
		--: is(clear, Boolean); is(soft, looks.Color)
		--: returns(looks.Color, Optional(List(looks.Shadow)))
		if not clear then return soft, nil end
		return color("chosen", selected.background_color), { { offset_x_rem = 0, offset_y_rem = 0, blur_radius_rem = 0, spread_rem = 0.0625, color = selected_line } }
	end
	-- Behind selected text.
	local function selected_at(clear)
		--: is(clear, Boolean)
		--: returns(looks.Color)
		return color("selected", clear and selected.background_color or thin(accent, 0.35))
	end
	local function halo_of(wide)
		--: is(wide, Number)
		--: returns(looks.TextHalo)
		return { color = color("halo", paper), width_em = HALO * wide }
	end
	local window_edge, finder_edge = halo_of(window_halo), halo_of(finder_halo)

	local inked, lined, accented = color("ink", ink), color("line", thin(line, 0.8 * edge)), color("accent", accent)
	-- For what is destructive, which has less contrast than the text and may need an outline sooner.
	local danger = colors.danger.value
	local function danger_halo(opacity, done, halo)
		--: is(opacity, Number); is(done, List(kinds.Effect)); is(halo, Number)
		--: returns(Number)
		local contrasts = look.minimum_text_contrast
		local wanted = is_blurred and effects.is_blurred(done) and contrasts.blurred_backdrop.value or contrasts.unblurred_backdrop.value
		return halo > 0 and halo or worst(danger, paper, opacity, accent) < wanted and 1 or 0
	end
	local function colors_at(opacity)
		--: is(opacity, Number)
		--: returns(markings.ControlColors)
		local for_danger = danger_halo(opacity, {}, halo_at(opacity, {}))
		local clear, halo = is_clear(opacity, {}), halo_at(opacity, {})
		return { background_color = thin(paper, opacity), border_color = thin(mixed(line, ink, 0.75), edge), text_color = ink, secondary_text_color = pale, destructive_text_color = danger, destructive_text_halo = for_danger > 0 and { color = paper, width_em = HALO * for_danger } or nil,
			active_background_color = clear and selected.background_color or thin(mixed(accent, paper, SOFT), opacity), active_border_color = clear and selected.outline_color or nil, selected_text_background_color = clear and selected.background_color or thin(ink, 0.25), selected_text_outline_color = clear and selected.outline_color or nil, corner_radius_px = CONTROL * round,
			text_halo = halo > 0 and { color = paper, width_em = HALO * halo } or nil }
	end
	local soft, over, around = marks_at(window_halo)
	local chosen, chosen_around = chosen_at(window_clear, soft)
	local ground, palest = color("ground", thin(paper, window)), color("pale", pale)
	local sheet_fill, tint = color("sheet", thin(paper, small)), min(1, small * 2)
	local found_soft, found_over = marks_at(finder_halo)
	local found, found_around = chosen_at(finder_clear, found_soft)
	-- A tint on something that can be pressed goes with the paper; its line stays.
	local pressed = { fill = window > 0 and over or looks.NONE, line = lined } --: is(pressed, { fill = looks.Color, line = looks.Color })

	-- What the search bar is made of (ui.search), in a sheet of its own for each place as a rule belongs to one.
	local function with_search(rules)
		--: is(rules, looks.StyleSheet)
		--: returns(looks.StyleSheet)
		rules.search_field = { element_kind = "field", background_color = color("field", thin(paper, 0.5)), border_color = lined, padding_inline_rem = 0.375, padding_block_rem = 0.125, corner_radius_rem = 0.375 * round, selected_text_background_color = selected_at(window_clear), selected_text_outline_color = window_clear and selected_line or nil }
		rules.search_button = { element_kind = "button", background_color = pressed.fill, border_color = pressed.line, padding_inline_rem = 0.5, padding_block_rem = 0.125, corner_radius_rem = 0.375 * round, conditional_styles = { { is_hovered = true, background_color = soft }, { is_disabled = true, text_color = palest } } }
		rules.search_check = { element_kind = "check", font_size_rem = 0.875, padding_block_rem = 0.125 }
		rules.search_note = { element_kind = "text", font_size_rem = 0.875, padding_block_rem = 0.1875 }
		rules.both = rules.both or { layout = { discriminator = "across", gap_rem = 0.375 } }
		rules.box = rules.box or { border_color = lined, corner_radius_rem = 0.1875 * round }
		return rules
	end
	-- Sheets are kept, as a rule that is another table is another rule.
	local texts, datas, folders, pictures, grids = {}, {}, {}, {}, {} --: is(grids, Map(Number, looks.StyleSheet))
	--: is(datas, Map(Number, looks.StyleSheet)); is(texts, Map(Number, looks.StyleSheet)); is(folders, Map(String, looks.StyleSheet)); is(pictures, Map(String, looks.StyleSheet))
	local function text(size)
		--: is(size, Number)
		--: returns(looks.StyleSheet)
		local known = texts[size] or looks.create_style_sheet(with_search({ page = { background_color = ground, text_color = inked, text_halo = window_edge, font_size_rem = letters, padding_inline_rem = 1.25 * space, padding_block_rem = space }, top = { padding_bottom_rem = 0.375 }, trouble = { font_size_rem = 0.875 },
			choice = { background_color = pressed.fill, border_color = pressed.line, padding_inline_rem = 0.625, padding_block_rem = 0.25, corner_radius_rem = 0.375 * round, conditional_styles = { { is_hovered = true, background_color = soft } } }, field = { selected_text_background_color = selected_at(window_clear), selected_text_outline_color = window_clear and selected_line or nil, font_size_rem = letters * size, conditional_styles = { { is_focused = true, outline_color = looks.NONE } } } }))
		texts[size] = known
		return known
	end
	-- What is in a file with data: a line for each entry, whose name is further in for each level.
	local function data(size)
		--: is(size, Number)
		--: returns(looks.StyleSheet)
		local known = datas[size] or looks.create_style_sheet(with_search({
			page = { background_color = ground, text_color = inked, text_halo = window_edge, font_size_rem = letters * size, padding_inline_rem = 0.5 * space, padding_block_rem = 0.5 * space },
			top = { padding_inline_rem = 0.5, padding_bottom_rem = 0.375 },
			path = { font_size_rem = 0.875, text_color = palest }, trouble = { font_size_rem = 0.875 }, field = { selected_text_background_color = selected_at(window_clear), selected_text_outline_color = window_clear and selected_line or nil, padding_inline_rem = 0.25 },
			choice = { background_color = pressed.fill, border_color = pressed.line, padding_inline_rem = 0.625, padding_block_rem = 0.25, corner_radius_rem = 0.375 * round, conditional_styles = { { is_hovered = true, background_color = soft } } },
			table = { conditional_styles = { { is_focused = true, outline_color = looks.NONE } } },
			-- Of a graph: the nodes that are selected.
			plane = { conditional_styles = { { is_focused = true, outline_color = looks.NONE } } }, mark = { corner_radius_rem = 0.5, conditional_styles = { { is_selected_or_checked = true, outline_color = accented } } },
			row = { layout = { discriminator = "places", columns = { { discriminator = "share", flex_factor = 2 }, { discriminator = "share", flex_factor = 3 } }, area_names_by_row = { { "name", "value" }, { "comment", "comment" }, { ".", "note" } } }, padding_inline_rem = 0.5, padding_block_rem = 0.1875, corner_radius_rem = 0.375 * round,
				conditional_styles = { { is_hovered = true, background_color = over }, { is_selected_or_checked = true, background_color = chosen, shadows = chosen_around }, { is_focused = true, outline_color = accented } } },
			font = { layout = { discriminator = "places", gap_rem = 0.75, columns = { { discriminator = "share", flex_factor = 1 }, { discriminator = "fit" } }, area_names_by_row = { { "one_of", "check" } } } },
			["in"] = { layout = { discriminator = "places", gap_rem = 0.375, columns = { { discriminator = "fixed", size_rem = 0.625 }, { discriminator = "share", flex_factor = 1 } }, area_names_by_row = { { "mark", "said" } } } },
			color = { layout = { discriminator = "places", gap_rem = 0.375, columns = { { discriminator = "fixed", size_rem = 0.75 }, { discriminator = "share", flex_factor = 1 }, { discriminator = "fit" } }, area_names_by_row = { { "mark", "said", "button" } } } },
			-- Triangles, as only what the row says of itself is read to those who can't see it.
			closed = { min_height_rem = 0.625, max_height_rem = 0.625, background_color = palest, clip_shape = { discriminator = "points", points = { { 0.2, 0 }, { 0.9, 0.5 }, { 0.2, 1 } } } },
			open = { min_height_rem = 0.625, max_height_rem = 0.625, background_color = palest, clip_shape = { discriminator = "points", points = { { 0, 0.2 }, { 1, 0.2 }, { 0.5, 0.9 } } } },
			box = { border_color = lined, corner_radius_rem = 0.1875 * round },
			-- As high in every font.
			menu = { background_color = color("solid", paper), border_color = lined, corner_radius_rem = INNER * round, padding_block_rem = 0.25, shadows = around }, item = { padding_inline_rem = 0.625, min_height_rem = 1.75, max_height_rem = 1.75, conditional_styles = { { is_focused = true, background_color = soft } } },
			said = {}, swatch = { min_height_rem = 0.75, max_height_rem = 0.75, border_color = lined, corner_radius_rem = 0.1875 * round }, number = { text_color = palest }, value = { padding_inline_start_rem = 0.75 }, comment = { text_color = palest }, note = { padding_inline_start_rem = 0.75, text_color = palest, font_size_rem = 0.875 }, much = { padding_inline_start_rem = 0.75, text_color = palest }, wrong = { padding_inline_start_rem = 0.75, font_size_rem = 0.875 },
		}))
		datas[size] = known
		return known
	end
	local smalls = {} --: is(smalls, Map(Number, looks.StyleRule))
	local function seen_in(size)
		--: is(size, Number)
		--: returns(looks.StyleRule)
		local side = M.SIDE * size
		local known = smalls[size]
		if known then return known end
		local new = { name = "rounded", element_kind = "picture", max_height_rem = side, max_width_rem = side, clip_shape = round > 0 and { discriminator = "round", corner_radius_rem = INNER * round } or nil } --: is(new, looks.StyleRule)
		smalls[size] = new
		return new
	end
	-- What opens over something else is solid.
	local over_all = { background_color = color("solid", paper), border_color = lined, corner_radius_rem = INNER * round, padding_block_rem = 0.25, shadows = around } --: is(over_all, looks.StyleRule)
	local item = { padding_inline_rem = 0.625, padding_block_rem = 0.25, conditional_styles = { { is_focused = true, background_color = soft } } } --: is(item, looks.StyleRule)
	-- What is around the cells of a table, which are drawn in `cells`.
	local destructive = { state_name = "destructive", text_color = color("danger", danger), text_halo = halo_of(danger_halo(min(window, small), backdrop.window, window_halo)) } --: is(destructive, looks.ConditionalStyle)
	local function table_(size)
		--: is(size, Number)
		--: returns(looks.StyleSheet)
		local button = { background_color = pressed.fill, border_color = pressed.line, padding_inline_rem = 0.625, padding_block_rem = 0.25, corner_radius_rem = 0.375 * round, conditional_styles = { { is_hovered = true, background_color = soft }, destructive, { is_focused = true, outline_color = accented } } } --: is(button, looks.StyleRule)
		local known = grids[size] or looks.create_style_sheet(with_search({
			page = { background_color = ground, text_color = inked, text_halo = window_edge, font_size_rem = letters * size, padding_inline_rem = 0.375 * space, padding_block_rem = 0.375 * space },
			top = { padding_inline_rem = 0.375, padding_bottom_rem = 0.375 }, trouble = { font_size_rem = 0.875 }, both = { layout = { discriminator = "across", gap_rem = 0.375 } }, note = { text_color = palest, font_size_rem = 0.875 },
			choice = button, button = button, field = { background_color = color("field", thin(paper, 0.5)), border_color = lined, padding_inline_rem = 0.375, padding_block_rem = 0.125, corner_radius_rem = 0.375 * round },
			menu = over_all, item = item,
		}))
		grids[size] = known
		return known
	end
	-- Finding and replacing in files: what is typed and chosen above, the matches in a list, and the text of the one that is selected.
	local searches = {} --: is(searches, Map(Number, looks.StyleSheet))
	local function search(size)
		--: is(size, Number)
		--: returns(looks.StyleSheet)
		-- A rule for each place, as something is laid by the name of its rule.
		local function label()
			--: returns(looks.StyleRule)
			return { font_size_rem = 0.875, padding_block_rem = 0.1875 }
		end
		local function input()
			--: returns(looks.StyleRule)
			return { background_color = color("field", thin(paper, 0.5)), border_color = lined, padding_inline_rem = 0.375, padding_block_rem = 0.125, corner_radius_rem = 0.375 * round, selected_text_background_color = selected_at(window_clear), selected_text_outline_color = window_clear and selected_line or nil }
		end
		local known = searches[size] or looks.create_style_sheet({
			find_label = label(), replace_label = label(), include_label = label(), exclude_label = label(), find = input(), replace = input(), include = input(), exclude = input(),
			page = { background_color = ground, text_color = inked, text_halo = window_edge, font_size_rem = letters * size, padding_inline_rem = 0.625 * space, padding_block_rem = 0.625 * space },
			top = { padding_bottom_rem = 0.5, layout = { discriminator = "down", gap_rem = 0.5 } },
			typed = { layout = { discriminator = "places", gap_rem = 0.375, columns = { { discriminator = "fit" }, { discriminator = "share", flex_factor = 1 }, { discriminator = "fit" }, { discriminator = "share", flex_factor = 1 } },
				area_names_by_row = { { "find_label", "find", "find", "find" }, { "replace_label", "replace", "replace", "replace" }, { "include_label", "include", "exclude_label", "exclude" } } } },
			status = { font_size_rem = 0.875, padding_block_rem = 0.3125 },
			field = { selected_text_background_color = selected_at(window_clear), selected_text_outline_color = window_clear and selected_line or nil },
			options = { layout = { discriminator = "across", gap_rem = 0.75 } }, check = { font_size_rem = 0.875 }, box = { border_color = lined, corner_radius_rem = 0.1875 * round },
			choice = { background_color = pressed.fill, border_color = pressed.line, padding_inline_rem = 0.625, padding_block_rem = 0.25, corner_radius_rem = 0.375 * round, conditional_styles = { { is_hovered = true, background_color = soft }, { is_disabled = true, text_color = palest } } },
			row = { padding_inline_rem = 0.375, padding_block_rem = 0.125, corner_radius_rem = 0.375 * round, conditional_styles = { { is_hovered = true, background_color = over }, { is_selected_or_checked = true, background_color = chosen, shadows = chosen_around }, { is_focused = true, outline_color = accented } } },
		})
		searches[size] = known
		return known
	end
	local cells = { selection_highlight = window_clear and selected or nil, text_color = ink, background_color = 0, opaque_background_color = paper, accent_color = accent, text_halo = window_halo > 0 and { color = paper, width_em = HALO * window_halo } or nil } --: is(cells, grid_shown.Colors)
	-- wides: of the list's columns after the name, in heights of the text; nil: as tiles.
	-- is_beside: for what is said of several chosen things beside the list, with tiles of this size.
	-- can_items_have_thumbnails: the list has a column for them.
	-- item_list_scroll_bar_width_rem: what is left free beside the rows but not beside their column headers.
	local function folder(size, wides, is_beside, can_items_have_thumbnails, item_list_scroll_bar_width_rem)
		--: is(size, Number); is(wides, Optional(List(Number))); is(is_beside, Boolean); is(can_items_have_thumbnails, Boolean); is(item_list_scroll_bar_width_rem, Number)
		--: returns(looks.StyleSheet)
		local side, key = M.SIDE * size, tostring(size) .. (wides and " " .. table.concat(wides, " ") or "") .. (is_beside and " beside" or "") .. (can_items_have_thumbnails and " thumbnails" or "") .. " " .. item_list_scroll_bar_width_rem
		local known = folders[key]
		if known then return known end
		local rows = { { is_hovered = true, background_color = over }, { is_selected_or_checked = true, background_color = chosen, shadows = chosen_around }, { state_name = "cut", opacity = 0.4 }, { state_name = "held", opacity = 0.4 }, { state_name = "away", opacity = 0 }, { state_name = "over", outline_color = accented, background_color = soft, shadows = around }, { is_focused = true, outline_color = accented, shadows = around }, { is_selected_or_checked = true, is_focused = true, shadows = chosen_around } } --: is(rows, List(looks.ConditionalStyle))
		local table_lay, row_lay, head_lay = { discriminator = "tiles", gap_rem = 0.5 * space, min_column_width_rem = side + 1 }, { discriminator = "down", gap_rem = 0.375, should_align_to_start = true }, nil
		--: is(table_lay, Optional(lays.LayoutStyle)); is(row_lay, lays.LayoutStyle); is(head_lay, Optional(lays.LayoutStyle))
		-- Where the columns have no room, what they say is on a second line.
		local narrow, row_below, head_below = 0, nil, nil --: is(row_below, Optional(lays.LayoutStyle)); is(head_below, Optional(lays.LayoutStyle))
		if wides then
			local columns, line, head = {}, {}, {} --: is(columns, List(lay_types.ColumnSize)); is(line, List(String)); is(head, List(String))
			if can_items_have_thumbnails then columns[1], line[1], head[1] = { discriminator = "fixed", size_rem = ICON }, "icon", "." end
			columns[#columns + 1] = { discriminator = "share", flex_factor = 1 }
			line[#line + 1], head[#head + 1] = "title", "head_title"
			for i, wide in ipairs(wides) do
				columns[#columns + 1] = { discriminator = "fixed", size_rem = wide }
				line[#line + 1], head[#head + 1] = "part_" .. i, "head_" .. i
				narrow = narrow + wide + 0.75
			end
			if #wides > 0 then
				local shares, first, second, head_first, head_second = {}, {}, {}, {}, {}
				--: is(shares, List(lay_types.ColumnSize)); is(first, List(String)); is(second, List(String)); is(head_first, List(String)); is(head_second, List(String))
				if can_items_have_thumbnails then shares[1], first[1], second[1], head_first[1], head_second[1] = { discriminator = "fixed", size_rem = ICON }, "icon", "icon", ".", "." end
				for i, wide in ipairs(wides) do
					shares[#shares + 1] = { discriminator = "share", flex_factor = wide }
					first[#first + 1], second[#second + 1], head_first[#head_first + 1], head_second[#head_second + 1] = "title", "part_" .. i, "head_title", "head_" .. i
				end
				narrow = (narrow + (can_items_have_thumbnails and ICON or 0) + NAME) * size
				row_below, head_below = { discriminator = "places", gap_rem = 0.5, columns = shares, area_names_by_row = { first, second } }, { discriminator = "places", gap_rem = 0.5, columns = shares, area_names_by_row = { head_first, head_second } }
				rows[#rows + 1] = { page_width_below_rem = narrow, layout = row_below }
			end
			table_lay, row_lay = nil, { discriminator = "places", gap_rem = 0.75, columns = columns, area_names_by_row = { line } }
			head_lay = { discriminator = "places", gap_rem = 0.75, columns = columns, area_names_by_row = { head } }
		end
		local status_marks = code_colors.get_change_mark_colors(ink)
		local rules = {
			page = { background_color = ground, text_color = inked, text_halo = window_edge, font_size_rem = letters, padding_inline_rem = 0.5 * space, padding_block_rem = 0.5 * space },
			table = { layout = table_lay, padding_block_rem = 0.25, conditional_styles = { { is_focused = true, outline_color = looks.NONE }, { state_name = "over", background_color = soft } } },
			row = { layout = row_lay, padding_inline_rem = 0.5, padding_block_rem = wides and 0.1875 or 0.5, corner_radius_rem = ITEM * round, conditional_styles = rows },
			-- `of`, as a page writes its style sheet before it knows what is in the rows.
			small = { element_kind = "cell", min_height_rem = side, max_height_rem = side },
			middle = { element_kind = "group", min_height_rem = side, layout = { discriminator = "places", columns = { { discriminator = "share", flex_factor = 1 }, { discriminator = "fit" }, { discriminator = "share", flex_factor = 1 } }, area_names_by_row = { { ".", "seen", "." } } } },
			seen = { element_kind = "picture", max_height_rem = side, max_width_rem = side },
			rounded = seen_in(size),
			middle_rounded = { element_kind = "group", min_height_rem = side, layout = { discriminator = "places", columns = { { discriminator = "share", flex_factor = 1 }, { discriminator = "fit" }, { discriminator = "share", flex_factor = 1 } }, area_names_by_row = { { ".", "rounded", "." } } } },
			words = { element_kind = "cell", background_color = sheet_fill, border_color = lined, corner_radius_rem = INNER * round, padding_inline_rem = 0.5, padding_block_rem = 0.375, font_size_rem = 0.75, min_height_rem = side, max_height_rem = side },
			card = { element_kind = "cell", background_color = sheet_fill, border_color = lined, corner_radius_rem = INNER * round, min_height_rem = side, max_height_rem = side },
			-- Something that others are in.
			place = { element_kind = "cell", background_color = color("place", thin(accent, 0.2 * tint)), border_color = color("place-line", thin(accent, 0.5 * edge)), corner_radius_rem = INNER * round, padding_inline_rem = 0.5, padding_block_rem = 0.375, font_size_rem = 0.75, min_height_rem = side, max_height_rem = side },
			other = { element_kind = "cell", background_color = color("other", thin(ink, OVER * tint)), border_color = lined, corner_radius_rem = INNER * round, text_color = palest, text_align = "center", padding_block_rem = side / 2 - 0.75, min_height_rem = side, max_height_rem = side },
			title = { element_kind = "cell", text_align = wides and "start" or "center", font_size_rem = 0.875, min_width_rem = wides and 1 or nil },
			note = { element_kind = "cell", text_align = "center", font_size_rem = 0.75, text_color = palest },
			nothing = { text_color = palest, padding_inline_rem = 1, padding_block_rem = 1 },
			-- A row's control keeps its room while it isn't seen, so that nothing moves when the pointer comes. It's seen while the keys are on it, wherever it's hidden otherwise.
			control = { element_kind = "button", font_size_rem = 0.75, padding_inline_rem = 0.375, padding_block_rem = 0.0625, corner_radius_rem = INNER * round, opacity = 0, conditional_styles = { { ancestor_style_name = "row", is_hovered = true, opacity = 1 }, { ancestor_style_name = "row", is_selected_or_checked = true, opacity = 1 }, { state_name = "on", opacity = 1 }, { is_hovered = true, background_color = over }, { is_focused = true, outline_color = accented, opacity = 1 } } },
			extras = { element_kind = "cell", min_height_rem = 1.375 },
			extras_group = { element_kind = "group", layout = { discriminator = "places", gap_rem = 0.375, columns = { { discriminator = "fit" }, { discriminator = "share", flex_factor = 1 } }, area_names_by_row = { { "control", "progress" } } } },
			progress = { element_kind = "range" },
			title_group = { element_kind = "group", layout = { discriminator = "down", gap_rem = 0.125 } },
			-- A sign before a name (list_view's Feed.sign), such as how a file stands in its repository: in the colors of the marks beside changed lines of a text.
			signed = { element_kind = "group", layout = wides and { discriminator = "places", gap_rem = 0.25, columns = { { discriminator = "fit" }, { discriminator = "share", flex_factor = 1 } }, area_names_by_row = { { "sign", "signed_name" } }, area_by_overlay_name = { signed_link = "signed_name" } }
				or { discriminator = "places", gap_rem = 0.25, columns = { { discriminator = "share", flex_factor = 1 }, { discriminator = "fit" }, { discriminator = "fit" }, { discriminator = "share", flex_factor = 1 } }, area_names_by_row = { { ".", "sign", "signed_name", "." } }, area_by_overlay_name = { signed_link = "signed_name" } } },
			sign = { element_kind = "text", conditional_styles = { { state_name = "conflicted", text_color = color("danger", danger) }, { state_name = "changed", text_color = color("status-changed", status_marks.changed) }, { state_name = "new", text_color = color("status-new", status_marks.added) }, { state_name = "ignored", text_color = palest } } },
			signed_name = { element_kind = "text", text_align = wides and "start" or "center" },
			signed_link = { element_kind = "link", text_align = wides and "start" or "center" },
			-- The layout "squares" (pdog.treemap). "target": where going in leads, which looks as under the pointer.
			squares = { element_kind = "plane", conditional_styles = { { is_focused = true, outline_color = looks.NONE } } },
			square_inside = { element_kind = "mark", background_color = color("place", thin(accent, 0.2 * tint)), border_color = color("place-line", thin(accent, 0.5 * edge)), corner_radius_rem = 0.25 * round, font_size_rem = 0.6875, padding_inline_rem = 0.25, padding_block_rem = 0.0625, conditional_styles = { { state_name = "target", background_color = soft }, { is_selected_or_checked = true, background_color = chosen, shadows = chosen_around } } },
			square = { element_kind = "mark", background_color = color("other", thin(ink, OVER * tint)), border_color = lined, corner_radius_rem = 0.25 * round, font_size_rem = 0.6875, padding_inline_rem = 0.25, padding_block_rem = 0.0625, conditional_styles = { { state_name = "target", background_color = soft }, { is_selected_or_checked = true, background_color = chosen, shadows = chosen_around } } },
			square_more = { element_kind = "mark", border_color = lined, corner_radius_rem = 0.25 * round, font_size_rem = 0.6875, text_color = palest, padding_inline_rem = 0.25, padding_block_rem = 0.0625 },
		} --: is(rules, looks.StyleSheet)
		if is_beside then
			-- What is said of several chosen things beside their list (pdog.side_preview): their previews as tiles without names, then what they have together, then what can be done with them.
			rules.page = { background_color = ground, text_color = inked, text_halo = window_edge, font_size_rem = letters, padding_inline_rem = 0.75 * space, padding_block_rem = 0.75 * space }
			rules.table = { layout = { discriminator = "tiles", gap_rem = 0.25 * space, min_column_width_rem = side }, max_height_rem = 3 * side + 1.5, conditional_styles = { { is_focused = true, outline_color = looks.NONE } } }
			rules.row = { layout = row_lay }
			rules.several = { element_kind = "group", layout = { discriminator = "down", gap_rem = 0.75, should_align_to_start = true } }
			rules.facts = { element_kind = "group", layout = { discriminator = "down", gap_rem = 0.1875, should_align_to_start = true } }
			rules.count = { element_kind = "text", font_size_rem = 1.125 }
			rules.kinds = { element_kind = "text", font_size_rem = 0.875, text_color = palest }
			rules.fact = { element_kind = "group", layout = { discriminator = "places", gap_rem = 0.75, columns = { { discriminator = "fit" }, { discriminator = "share", flex_factor = 1 } }, area_names_by_row = { { "fact_label", "fact_text" } } } }
			rules.fact_label = { element_kind = "text", font_size_rem = 0.875, text_color = palest }
			rules.fact_text = { element_kind = "text", font_size_rem = 0.875 }
			rules.unread = { element_kind = "group", layout = { discriminator = "across", gap_rem = 0.5 } }
			rules.actions = { element_kind = "group", layout = { discriminator = "across", gap_rem = 0.375 } }
			rules.action = { element_kind = "button", font_size_rem = 0.875, background_color = pressed.fill, border_color = pressed.line, padding_inline_rem = 0.625, padding_block_rem = 0.25, corner_radius_rem = 0.375 * round, conditional_styles = { { is_hovered = true, background_color = soft }, destructive, { is_focused = true, outline_color = accented } } }
		end
		if wides and head_lay then
			rules.icon = { element_kind = "cell", min_height_rem = ICON, max_height_rem = ICON }
			rules.icon_middle = { element_kind = "group", min_height_rem = ICON, layout = { discriminator = "places", columns = { { discriminator = "share", flex_factor = 1 }, { discriminator = "fit" }, { discriminator = "share", flex_factor = 1 } }, area_names_by_row = { { ".", "icon_seen", "." } }, area_by_overlay_name = { icon_over = "icon_seen", icon_going = "icon_seen" } } }
			rules.icon_seen = { element_kind = "picture", max_height_rem = ICON, max_width_rem = ICON }
			-- A row's control over its picture. Its plate is this opaque whatever the look says of surfaces, as any picture can be under the sign. It hides most of
			-- the picture, so it's seen while the pointer is over the row, and for what is on but doesn't go (a paused file); what goes has the mark instead.
			local plate = color("plate", thin(paper, 0.8))
			rules.icon_over = { element_kind = "button", font_size_rem = 0.75, padding_inline_rem = 0.375, padding_block_rem = 0.0625, corner_radius_rem = INNER * round, background_color = plate, opacity = 0, conditional_styles = { { state_name = "on", opacity = 1 }, { state_name = "going", opacity = 0 }, { ancestor_style_name = "row", is_hovered = true, opacity = 1 }, { is_hovered = true, background_color = color("plate-over", thin(mixed(ink, paper, OVER), 0.9)) }, { is_focused = true, outline_color = accented, opacity = 1 } } }
			-- The mark of what goes: three bars of 2 pixels on a plate of their own, 10 pixels wide and high, at the lower corner of the picture where a line ends. It
			-- gives way to the control.
			rules.icon_going = { element_kind = "group", min_height_rem = ICON, layout = { discriminator = "places", should_align_to_end = true, columns = { { discriminator = "share", flex_factor = 1 }, { discriminator = "fit" } }, area_names_by_row = { { ".", "icon_going_sign" } } }, conditional_styles = { { ancestor_style_name = "row", is_hovered = true, opacity = 0 } } }
			rules.icon_going_sign = { element_kind = "group", background_color = plate, corner_radius_rem = 0.125 * round, padding_inline_rem = 0.0625, padding_block_rem = 0.0625, layout = { discriminator = "places", gap_rem = 0.0625, columns = { { discriminator = "fit" }, { discriminator = "fit" }, { discriminator = "fit" } }, area_names_by_row = { { "icon_going_low", "icon_going_high", "icon_going_middle" } } } }
			rules.icon_going_low = { element_kind = "group", background_color = inked, min_width_rem = 0.125, min_height_rem = 0.25 }
			rules.icon_going_high = { element_kind = "group", background_color = inked, min_width_rem = 0.125, min_height_rem = 0.5 }
			rules.icon_going_middle = { element_kind = "group", background_color = inked, min_width_rem = 0.125, min_height_rem = 0.375 }
			-- A folder with its tab: the corners are shares of the width and height.
			rules.folder_icon = { element_kind = "group", background_color = accented, min_height_rem = ICON, clip_shape = { discriminator = "points", points = { { 0.08, 0.17 }, { 0.42, 0.17 }, { 0.5, 0.28 }, { 0.92, 0.28 }, { 0.92, 0.83 }, { 0.08, 0.83 } } } }
			rules.icon_control = { element_kind = "group", background_color = color("other", thin(ink, OVER * tint)), border_color = lined, corner_radius_rem = INNER * round, min_height_rem = ICON, layout = { discriminator = "places", columns = { { discriminator = "share", flex_factor = 1 }, { discriminator = "fit" }, { discriminator = "share", flex_factor = 1 } }, area_names_by_row = { { ".", "control", "." } } } }
			-- The bar and its gap are as high as the padding above the number, so that the number is level with the texts beside it.
			rules.value_with_bar = { element_kind = "group", layout = { discriminator = "down", gap_rem = 0.0625 }, padding_top_rem = 0.25 }
			rules.value_bar = { element_kind = "meter", font_size_rem = 0.5, text_color = accented }
			rules.head = { element_kind = "group", layout = head_lay, padding_inline_start_rem = 0.5, padding_inline_end_rem = 0.5 + item_list_scroll_bar_width_rem, padding_block_rem = 0.125, conditional_styles = head_below and { { page_width_below_rem = narrow, layout = head_below } } or nil }
			rules.head_title = { element_kind = "button", font_size_rem = 0.8125, text_color = palest, padding_block_rem = 0.125, corner_radius_rem = INNER * round, conditional_styles = { { is_hovered = true, background_color = over }, { is_focused = true, outline_color = accented } } }
			for i in ipairs(wides) do
				rules["part_" .. i] = { element_kind = "cell", font_size_rem = 0.8125, text_color = palest }
				rules["head_" .. i] = { element_kind = "button", font_size_rem = 0.8125, text_color = palest, padding_block_rem = 0.125, corner_radius_rem = INNER * round, conditional_styles = { { is_hovered = true, background_color = over }, { is_focused = true, outline_color = accented } } }
			end
		end
		known = looks.create_style_sheet(rules)
		folders[key] = known
		return known
	end
	-- “mark”: what goes when it's cropped. “draft”: what stays.
	-- trying: a color instead of the one that is set.
	local own_behind = colors.picture_background.value
	local function picture(behind, trying)
		--: is(behind, String); is(trying, Optional(Number))
		--: returns(looks.StyleSheet)
		local filled = trying or own_behind or paper
		-- What is written on it is in the usual color, which may be hard to read on another ground.
		local is_hard = behind == "color" and contrast(ink, mixed(filled, paper, floor(filled / 2 ^ 24) % 256 / 255)) < 4.5
		local page = { text_color = inked, text_halo = halo_of(outlined or (behind == "nothing" or is_hard) and 1 or 0), font_size_rem = letters } --: is(page, looks.StyleRule)
		if behind == "color" then page.background_color = color("behind", filled)
		elseif behind == "checkerboard" then page.background_layers = { { discriminator = "picture", picture_name = M.CHECKERS, fit_mode = "tile", image_width_rem = SQUARE * 2 } } end
		local outline = look.crop_tool.outline_scale.value
		local known = not trying and pictures[behind] or looks.create_style_sheet({ page = page, trouble = { font_size_rem = 0.875 }, both = { layout = { discriminator = "across", gap_rem = 0.375 } },
			choice = { background_color = pressed.fill, border_color = pressed.line, padding_inline_rem = 0.625, padding_block_rem = 0.25, corner_radius_rem = 0.375 * round, conditional_styles = { { is_hovered = true, background_color = soft } } },
			plane = { conditional_styles = { { is_focused = true, outline_color = looks.NONE } } }, mark = { background_color = color("cut", thin(colors.crop_shade.value, look.crop_tool.shade_opacity.value)) },
			draft = { name = "kept", shadows = outline > 0 and { { offset_x_rem = 0, offset_y_rem = 0, blur_radius_rem = 0, spread_rem = 0.125 * outline, color = color("kept-around", paper) }, { offset_x_rem = 0, offset_y_rem = 0, blur_radius_rem = 0, spread_rem = 0.0625 * outline, color = color("kept-line", ink) } } or nil } })
		if not trying then pictures[behind] = known end
		return known
	end
	local own_button = { background_color = pressed.fill, border_color = pressed.line, padding_inline_rem = 0.625, padding_block_rem = 0.25, corner_radius_rem = 0.375 * round, conditional_styles = { { is_hovered = true, background_color = soft }, { is_focused = true, outline_color = accented } } } --: is(own_button, looks.StyleRule)
	local document = { ink = ink, pale = pale, line = thin(line, max(0.5, 0.8 * edge)), accent = accent, raised = thin(ink, 0.08), letters = letters, own_paper = is_opacity_set and window or 1, halo = window_halo > 0 and { color = paper, wide = HALO * window_halo } or nil,
		sheet = looks.create_style_sheet(with_search({ page = { background_color = ground, text_color = inked, text_halo = window_edge, font_size_rem = letters }, top = { padding_inline_rem = 1.25 * space }, trouble = { font_size_rem = 0.875, padding_block_rem = 0.375 }, search_bar = { layout = { discriminator = "across", gap_rem = 0.5 }, padding_block_rem = 0.5 },
			choice = { background_color = pressed.fill, border_color = pressed.line, padding_inline_rem = 0.625, padding_block_rem = 0.25, corner_radius_rem = 0.375 * round, conditional_styles = { { is_hovered = true, background_color = soft } } },
			-- Instead of the document: why it isn't there, and buttons that change that.
			says = { padding_inline_rem = 1, padding_block_rem = 0.75, layout = { discriminator = "down", gap_rem = 0.625 } }, buttons = { layout = { discriminator = "across", gap_rem = 0.375 } } })) } --: is(document, Document)
	return {
		readable = is_readable, fade_below = look.stacking.fade_below.value, edit_on_open = look.edit_on_open.value, document = document, search = search, folder = folder, data = data, table = table_, cells = cells, seen_in = seen_in, text = text, picture = picture, picture_background = own_behind, behind = look.transparent_picture_background.value, background = background, picture_mode = look.picture.scaling_mode.value, insets = look.picture.nine_patch_edges_pixels.value, through = look.click_through_empty_space.value,
		lists = arranged(look), font = font, code_font = code_font, editor = look.text_editor, hides = hidden_by(look.window_controls), button_content = look.button_content.value, model = look.model, help = { problems = look.typing_help.problem_markers.value, completion = look.typing_help.completion_suggestions.value, explanations = look.typing_help.hover_explanations.value, replace_text_while_typing = look.typing_help.replace_text_while_typing.value },
		font_file = looks.create_style_sheet({ page = { background_color = ground, text_color = inked, text_halo = window_edge, font_size_rem = letters }, top = { padding_inline_rem = 1, padding_block_rem = 0.75, layout = { discriminator = "down", gap_rem = 0.25 } }, heading = { font_size_rem = 1.25 }, about = { element_kind = "text", text_color = palest, font_size_rem = 0.875 },
			buttons = { element_kind = "group", layout = { discriminator = "across", gap_rem = 0.375 } }, choice = { element_kind = "button", background_color = pressed.fill, border_color = pressed.line, padding_inline_rem = 0.625, padding_block_rem = 0.25, corner_radius_rem = 0.375 * round, conditional_styles = { { is_hovered = true, background_color = soft }, { is_focused = true, outline_color = accented } } },
			field = { background_color = color("field", thin(paper, 0.5)), border_color = lined, padding_inline_rem = 0.5, padding_block_rem = 0.3125, corner_radius_rem = 0.375 * round, selected_text_background_color = selected_at(window_clear), selected_text_outline_color = window_clear and selected_line or nil } }),
		unknown = looks.create_style_sheet({ page = { background_color = ground, text_color = inked, text_halo = window_edge, font_size_rem = letters, padding_inline_rem = 1, padding_block_rem = 1 }, text = {} }),
		settings_of_item = looks.create_style_sheet({
			page = { background_color = ground, text_color = inked, text_halo = window_edge, font_size_rem = letters, padding_inline_rem = 1.25 * space, padding_block_rem = 1.25 * space },
			everything = { layout = { discriminator = "down", gap_rem = 0.75 * space } }, heading = { font_size_rem = 1.125 * letters, padding_top_rem = 0.75 * space },
			button = own_button, choice = own_button, box = { border_color = lined, corner_radius_rem = 0.1875 * round }, note = { element_kind = "text", text_color = palest, font_size_rem = 0.875 * letters }, warning = { element_kind = "text", text_color = color("danger", danger) },
			line = { layout = { discriminator = "places", gap_rem = 0.5 * space, columns = { { discriminator = "share", flex_factor = 1 }, { discriminator = "fit" } }, area_names_by_row = { { "label", "label" }, { "layer", "action" }, { "outranked", "outranked" } } } },
			one_row_line = { layout = { discriminator = "places", gap_rem = 0.5 * space, columns = { { discriminator = "share", flex_factor = 1 }, { discriminator = "fit" } }, area_names_by_row = { { "label", "action" } } } },
			new_preset = { layout = { discriminator = "across", gap_rem = 0.5 * space } }, preset_name = { min_width_rem = 16 },
			label = {}, layer = {}, action = { conditional_styles = { { is_disabled = true, text_color = palest } } }, outranked = { text_color = palest, font_size_rem = 0.875 * letters },
			buttons = { layout = { discriminator = "across", gap_rem = 0.5 * space } },
			field = { background_color = color("field", thin(paper, 0.5)), border_color = lined, padding_inline_rem = 0.5, padding_block_rem = 0.25, corner_radius_rem = 0.375 * round, selected_text_background_color = selected_at(window_clear), selected_text_outline_color = window_clear and selected_line or nil },
			menu = over_all, item = item,
		}),
		sharing = looks.create_style_sheet({
			page = { background_color = ground, text_color = inked, text_halo = window_edge, font_size_rem = letters, padding_inline_rem = 1.25 * space, padding_block_rem = 1.25 * space },
			everything = { layout = { discriminator = "down", gap_rem = 0.75 * space } }, heading = { font_size_rem = 1.125 },
			button = own_button, choice = own_button, box = { border_color = lined, corner_radius_rem = 0.1875 * round }, about = { text_color = palest, font_size_rem = 0.875 },
			scan = { layout = { discriminator = "down", gap_rem = 0.5 * space } }, address = { text_color = palest, font_size_rem = 0.875 },
			actions = { layout = { discriminator = "across", gap_rem = 0.5 * space } }, device = { layout = { discriminator = "down", gap_rem = 0.25 * space } },
			menu = over_all, item = item,
		}),
		palette = looks.create_style_sheet({
			page = { background_color = color("ground", thin(paper, finder)), text_color = inked, text_halo = finder_edge, font_size_rem = letters },
			top = { padding_inline_rem = 0.75, padding_block_rem = 0.75 },
			words = { selected_text_background_color = selected_at(finder_clear), selected_text_outline_color = finder_clear and selected_line or nil, font_size_rem = 1.25, padding_inline_rem = 0.25, padding_block_rem = 0.25, conditional_styles = { { is_focused = true, outline_color = looks.NONE } } },
			table = { padding_inline_rem = 0.5, padding_bottom_rem = 0.5, conditional_styles = { { is_focused = true, outline_color = looks.NONE } } },
			row = { layout = { discriminator = "places", gap_rem = 0.75, columns = { { discriminator = "fixed", size_rem = 2.25 }, { discriminator = "fit" }, { discriminator = "share", flex_factor = 1 }, { discriminator = "fit" } }, area_names_by_row = { { "small", "label", "note", "hint" } } }, padding_inline_rem = 0.5, padding_block_rem = 0.25, corner_radius_rem = 0.375 * round,
				conditional_styles = { { is_hovered = true, background_color = found_over }, { is_selected_or_checked = true, background_color = found, shadows = found_around } } },
			small = { min_height_rem = 1.75, max_height_rem = 1.75 }, seen = { max_height_rem = 1.75, max_width_rem = 2.25 },
			label = { padding_block_rem = 0.125, conditional_styles = { { state_name = "destructive", text_color = color("danger", danger), text_halo = halo_of(danger_halo(finder, backdrop.finder, finder_halo)) } } }, note = { padding_block_rem = 0.125, text_color = palest }, hint = { padding_block_rem = 0.125, text_color = palest }, key = { text_color = palest, border_color = lined, padding_inline_rem = 0.375, corner_radius_rem = 0.1875 * round, conditional_styles = { { is_hovered = true, background_color = soft } } },
			nothing = { text_color = palest, padding_inline_rem = 1, padding_block_rem = 0.5 },
			help = { text_color = palest, font_size_rem = 0.875, padding_inline_rem = 0.3 },
		}),
		colors = colors_at(menu), marking = colors_at(marking), panel = colors_at(panel), opaque = colors_at(1), backdrop = backdrop, marking_opacity = marking, panel_opacity = panel,
		line = thin(mixed(line, ink, 0.75), edge), corner_radii_px = { window = WINDOW * round, control = CONTROL * round }, window = window, checkers = { one = mixed(paper, ink, 0.92), other = mixed(paper, ink, 0.75) },
	}
end

return M
