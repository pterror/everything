-- How the windows of things are shown on the desktop (pdog.presentation): the window shows only the thing, without a frame. Its name, messages and drag handle are beside it (ui.adjacent_controls), in
-- separate surfaces, and its actions are in a marking menu (ui.marking_menu).
--
--   new({ windows, person, bindings, hands, tools, blurs, picture_of, now_ms, log }) -> a Presentation
--     hands: descriptions of the gestures on a control for users, by command id. tools: actions that work on the drawn window, such as a lens
--     beside: what stands on which side of a window (pdog.default_configuration). tabs_above(): whether the tab strip is above the controls that are above the window, and not between them and the window
--     states: pdog.window_states, which each window tells what it hears of the keyboard and of being moved, and which says where it's fainter under another one; nil: windows have no states
--     blurs(can): whether the desktop can blur what is behind a window. picture_of(list, w, h, scale): draws a display list on the CPU, w by h device pixels
local arranges = require("ui.layout_functions")
local bars = require("ui.bar")
local besides = require("ui.adjacent_controls")
--: local window_path_popups = require("pdog.window_path_popup")
local buttons = require("ui.buttons")
--: local action_button_controls = require("controls.action_button_control")
--: local row_control_areas = require("controls.row_control_area")
--: local user_interface_control_areas = require("controls.user_interface_control_area")
--: local user_interface_control_drop_targets = require("controls.user_interface_control_drop_target")
--: local user_interface_controls = require("controls.user_interface_control")
local control_height = require("ui.control_height")
local bindings = require("ui.input_bindings")
local changes = require("object_store.change_tracking")
local choosers = require("ui.chooser")
local controls = require("ui.control")
local desktop_palette = require("pdog.desktop_palette")
local window_borders = require("ui.window_border")
local elements = require("ui.elements")
local opaque_regions = require("draw.opaque_region")
local formatted_text_view = require("ui.formatted_text_view")
local help_popups = require("ui.help_popup")
--: local markdown_elements = require("ui.markdown_elements")
local json = require("web.json")
local kinds = require("backdrop.effect_interface")
local keeping = require("ui.persistent_state")
local lists = require("draw.display_list")
local behinds = require("backdrop.backdrop_renderer")
local effects = require("backdrop.effects")
local seens = require("pdog.theme")
local markings = require("ui.marking_menu")
local nears = require("ui.attached_popup")
local placed = require("window.saved_position")
local planes = require("ui.zoomable_plane")
local popups = require("window.popup")
local presentations = require("pdog.presentation")
local raster = require("draw.raster")
local shipped = require("pdog.default_configuration")
local shown = require("ui.window_renderer")
local side_preview = require("pdog.side_preview")
local nested_parts = require("pdog.embedded_viewers")
local tab_strips = require("ui.tab_strip")
local toolbars = require("ui.toolbar")
local typing = require("ui.text_field_renderer")
local ui_windows = require("ui.window")
local way = require("pdog.viewer")
local window_states = require("pdog.window_states")
local windows = require("window.window")

--: extends(planes.WindowRectCallback, windows.WindowRectCallback)
--: extends(presentations.Size, ui_windows.InitialSize)

--: extends(presentations.Spot, placed.ScreenPosition)
--: Tool = { id = String, run = Function({ ui_windows.WindowContext, Optional(presentations.Point) }, {}) }
--: is_data_type(Tool)
-- What the controls beside a window continue from when other content replaces theirs in the same window, as "next" does: the pointer may be on
-- a button, whose popup then stays open. control_rows_width_limit_px: the width that the rows of buttons were wrapped at.
--: AdjacentControlsStateBeforeContentReplacement = { popups_released_for_replacement_content = Optional(besides.ReleasedAdjacentControlPopups), is_pointer_over_control_rows = Boolean, control_rows_width_limit_px = Optional(Number), dismissed_button_hint_text = Optional(String) }
--: is_data_type(AdjacentControlsStateBeforeContentReplacement)
--: Options = { formatted_text_view_constructor = formatted_text_view.CreateFormattedTextView, create_markdown_elements = markdown_elements.CreateMarkdownElements, states = Optional(window_states.States), tabs_above = Function({}, { Boolean }), windows = ui_windows.Windows, person = elements.UserPreferences, bindings = bindings.BindingIndex, hands = Map(String, String), beside = List(shipped.Beside), tools = List(Tool), blurs = Function({ Boolean }, {}), picture_of = Function({ lists.DisplayList, Number, Number, Number }, { raster.Surface }), now_ms = Function({}, { Number }), log = Function({ String }, {}), create_window_path_popup = window_path_popups.CreateWindowPathPopup,
--:   create_row_control_area = Function({ row_control_areas.RowControlAreaDependencies }, { user_interface_control_areas.UserInterfaceControlArea, user_interface_control_drop_targets.UserInterfaceControlDropTarget }),
--:   create_action_button_control = Function({ action_button_controls.ActionButtonControlDependencies }, { user_interface_controls.UserInterfaceControl }),
--:   create_height_limited_scrolling_element = Function({ elements.Element, Number, elements.ScrollingLayout, bars.ScrollBarState }, { elements.Element }),
--: }
--: is_data_type(Options); extends(Options, formatted_text_view.FormattedTextViewDependency); extends(Options, markdown_elements.MarkdownElementsDependency)

-- SETTLED_MS: delay after the last change before the input region is recomputed. EDGES: width of the resize border, as in ui.window (logical pixels). MOST_PLACES: maximum number of rectangles in the input region;
-- compositors add them one at a time, at a cost that grows with the number already there.
local SETTLED_MS, EDGES, MOST_PLACES = 150, 6, 1000
-- In device pixels.
local HALVED_FROM = 2 ^ 20
-- What changes all the time, such as a film: it's recomputed this often, if that took no longer than CHEAP_MS the last time.
local AGAIN_MS, CHEAP_MS = 300, 8
-- Between two controls on the same side, and between a control and its panel (logical pixels).
local GAP = 4
-- The controls that say what they do, after the pointer has been on them for HINT_MS.
local HINT_MS = 500
local HINTED = { handle = true, name = true, copy_path = true, info = true } --: is(HINTED, Set(String))
-- The minimum width of a toolbar (logical pixels), and how long the pointer rests on the content before the controls disappear, if the toolbar asks for that (ms).
local TOOLBAR, IDLE = 300, 2500
-- For how long the controls are kept without anything that they note being written (ms).
local CONTROLS_MS = 50
-- How long the pointer rests on an item before its preview is shown (ms), how much of a text (bytes, lines), and how far from the pointer it is (logical pixels).
local HOVER_MS, HOVER_BYTES, HOVER_LINES, HOVER_GAP = 500, 700, 14, 14

local function plate(list, w, h, args)
	list:round_rect(0, 0, w, h, args[3] or 0, args[1], 1, args[2])
end
--: is(plate, elements.DrawFunction)

-- Six dots, the usual sign for something that can be dragged.
local function dots(list, w, h, args, status)
	list:round_rect(0, 0, w, h, args[5] or 0, status.is_hovered and args[4] or args[1], 1, args[2])
	for i = 0, 2 do
		for k = 0, 1 do
			if (args[6] or 0) > 0 then list:round_rect(w / 2 - 6 + k * 7, h / 2 - 9 + i * 6, 5, 5, 2.5, args[6]) end
			list:round_rect(w / 2 - 5 + k * 7, h / 2 - 8 + i * 6, 3, 3, 1.5, args[3])
		end
	end
end
--: is(dots, elements.DrawFunction)

local PADDED = { measure_intrinsic_widths = function(children)
	local narrow, wide = children.get_child(2):measure_intrinsic_widths()
	return narrow + 20, wide + 20
end, place_children = function(children, room)
	local inner = children.get_child(2)
	local _, h = inner:measure(room.width - 20, nil)
	local high, top = control_height.get_height_and_content_top(h)
	inner:set_position(10, top)
	children.get_child(1):measure(room.width, high)
	children.get_child(1):set_position(0, 0)
	return room.width, high
end } --: is(PADDED, elements.LayoutManager)

-- Longer notes are wrapped at this width (logical pixels).
local NOTE = 440
local WRAPPED = { measure_intrinsic_widths = function(children)
	local narrow, whole = children.get_child(1):measure_intrinsic_widths()
	return math.min(NOTE, narrow), math.min(NOTE, whole)
end, place_children = function(children, room)
	local w, h = children.get_child(1):measure(math.min(NOTE, room.width), nil)
	children.get_child(1):set_position(0, 0)
	return w, h
end } --: is(WRAPPED, elements.LayoutManager)

-- The controls above a small window can be this wide together, although it's narrower; and what is left for the last one, after a row of buttons. Logical pixels.
local LEAST_ROW, AFTER_ROW = 480, 40
local CONTROL_ROWS = arranges.create_column_layout(3)
-- A panel of choices is at most this wide, and half as high as a window can be on its screen (PANEL_HIGH of it, or of ROOM_HIGH if the desktop doesn't say). Logical pixels.
local PANEL_WIDE, PANEL_HIGH, ROOM_HIGH = 720, 0.5, 960

local function wide(least)
	--: is(least, Number)
	--: returns(elements.LayoutManager)
	return { measure_intrinsic_widths = function() return least, least end, place_children = function(children, room)
		local w, h = children.get_child(1):measure(room.width, nil)
		children.get_child(1):set_position(0, 0)
		return w, h
	end }
end
local WIDE, WIDE_PATH = wide(260), wide(560)
--: Fitting = { sign = String, count = Number }

-- In a square of 16: two links of a chain, for the path, which is to be told from the sign for copying the content; or a tick.
local function copy_path_sign(list, w, h, args, status)
	list:round_rect(0, 0, w, h, args[3] or 0, status.is_hovered and args[4] or args[1], 1, args[2])
	local x, y, color, outline = w / 2 - 8, h / 2 - 8, args[5] or 0, args[6] or 0
	if (args[7] or 0) == 1 then
		local tick = { x + 3, y + 8.5, x + 6.5, y + 12, x + 13, y + 4 }
		if outline ~= 0 then list:stroke(tick, 4, outline) end
		return list:stroke(tick, 1.8, color)
	end
	-- Open toward each other, and joined by the bar between them.
	local left = { x + 6.5, y + 4.5, x + 4.5, y + 4.5, x + 2.5, y + 5.5, x + 1.5, y + 8, x + 2.5, y + 10.5, x + 4.5, y + 11.5, x + 6.5, y + 11.5 }
	local right = { x + 9.5, y + 4.5, x + 11.5, y + 4.5, x + 13.5, y + 5.5, x + 14.5, y + 8, x + 13.5, y + 10.5, x + 11.5, y + 11.5, x + 9.5, y + 11.5 }
	local bar = { x + 5.5, y + 8, x + 10.5, y + 8 }
	if outline ~= 0 then
		list:stroke(left, 4, outline)
		list:stroke(right, 4, outline)
		list:stroke(bar, 4, outline)
	end
	list:stroke(left, 1.5, color)
	list:stroke(right, 1.5, color)
	list:stroke(bar, 1.5, color)
end
--: is(copy_path_sign, elements.DrawFunction)

-- In a square of 16: an i in a circle.
local function info_sign(list, w, h, args, status)
	list:round_rect(0, 0, w, h, args[3] or 0, status.is_hovered and args[4] or args[1], 1, args[2])
	local x, y, color, outline = w / 2 - 8, h / 2 - 8, args[5] or 0, args[6] or 0
	local stem, dot = { x + 8, y + 7.25, x + 8, y + 11.25 }, { x + 8, y + 4.75, x + 8, y + 5.25 }
	if outline ~= 0 then
		list:round_rect(x + 0.5, y + 0.5, 15, 15, 7.5, nil, 3.5, outline)
		list:stroke(stem, 3.5, outline)
	end
	list:round_rect(x + 0.5, y + 0.5, 15, 15, 7.5, nil, 1.5, color)
	list:stroke(stem, 1.6, color)
	list:stroke(dot, 1.8, color)
end
--: is(info_sign, elements.DrawFunction)

-- As in ui.adjacent_controls. raw: the bindings decide what a gesture on it does. at: it belongs to a box in the window.
--: Stand = { raw = Boolean, make = Function({ String }, { elements.Element }) }
local SIDES = { tabs = { "top_left", "top_right" }, top = { "top", "top" }, right = { "right", "right" }, bottom = { "bottom", "bottom" }, left = { "left", "left" }, top_left = { "top_left", "top_right" }, top_right = { "top_right", "bottom_right" }, bottom_left = { "bottom_left", "bottom_right" }, over_bottom = { "bottom", "top" }, below = { "bottom", "bottom" }, bottom_end = { "bottom_right", "bottom_left" } }
--: is(SIDES, Map(String, List(popups.PopupAlignment)))
-- The same alignment at the top and at the bottom.
local AT_TOP = { bottom_left = "top_left", bottom = "top", bottom_right = "top_right" }
local AT_BOTTOM = { top_left = "bottom_left", top = "bottom", top_right = "bottom_right" }
--: is(AT_TOP, Map(String, popups.PopupAlignment)); is(AT_BOTTOM, Map(String, popups.PopupAlignment))

-- over: what is in the window that it's to be shown in, or nil for a new one. is_added: what is in it stays, as another tab.
local function open_window(o, options, over, is_added, state_before_content_replacement)
	--: is(o, Options); is(options, presentations.WindowOptions); is(over, Optional(ui_windows.WindowContentHandle)); is(is_added, Boolean)
	--: is(state_before_content_replacement, Optional(AdjacentControlsStateBeforeContentReplacement))
	--: returns(Optional(presentations.Window), Optional(String))
	local person, view, noted, beside_kept = o.person, options.view, changes.create_change_log(), keeping.new(nil)
	local inside, opened = nil, nil
	--: is(inside, Optional(ui_windows.WindowContext)); is(opened, Optional(ui_windows.WindowContentHandle))
	-- What is made with the window. One table, as `with` is at LuaJIT's limit of 60 upvalues.
	local popups_of_this_window = { adjacent_controls = nil, marking_menu = nil, window_path_popup = nil }
	--: is(popups_of_this_window, { adjacent_controls = Optional(besides.AdjacentControls), marking_menu = Optional(markings.MarkingMenu), window_path_popup = Optional(window_path_popups.WindowPathPopup) })
	local stays_here = false
	-- What this content says of its window to o.states. is_pointed: the pointer is in the window. is_carried: the window is being moved since a press here.
	local is_pointed, is_carried = false, false
	local member = { covers = function()
		local win, seen = inside and inside.window, options.get_theme()
		local rects = {} --: is(rects, List(window_states.Rect))
		if not win or not seen.readable then return { rects = rects, fade = 0 } end
		local w, h, own = win.device_width / win.scale, win.device_height / win.scale, view.readable
		if own then
			for i, one in ipairs(own(w, h)) do rects[i] = { x = one.x, y = one.y, w = one.w, h = one.h } end
		else rects[1] = { x = 0, y = 0, w = w, h = h } end
		return { rects = rects, fade = seen.fade_below }
	end } --: is(member, window_states.Member)
	local function tell_states(e)
		--: is(e, windows.WindowEvent)
		--: returns()
		local all, tag = o.states, inside and inside.window.tag
		if not all or not tag then return end
		if e.discriminator == "focus" then
			all.focus(tag, e.is_window_focused)
		elseif e.discriminator == "resize" then
			all.look()
		elseif e.discriminator == "pointer_move" then
			-- The desktop gives the pointer back when it has moved the window, and tells nothing of a move otherwise.
			if is_carried then all.move() elseif not is_pointed then all.look() end
			is_pointed = true
		elseif e.discriminator == "pointer_leave" and not e.popup then
			-- A desktop that moves the window itself takes the pointer, and the button's release with it. It tells nothing else of that, so each time the pointer goes, windows are looked at
			-- for a while.
			is_pointed, is_carried = false, false
			all.move()
		elseif e.discriminator == "pointer_button" and not e.is_pressed then
			is_carried = false
		else end
	end
	-- taken: what the current input region was computed from. wants_taken, wanted_since: the same for the next one, and since when it's unchanged. In a window that had another content, that one decided last what the window takes.
	local taken, wants_taken, wanted_since = over and "\0" or "", "", 0
	local places, had_edges = nil, false --: is(places, Optional(List(lists.LogicalRect)))
	local function colors_now()
		--: returns(markings.ControlColors)
		return options.get_theme().colors
	end
	-- The controls as they are now. Making them takes a while (every toolbar's parts, every row of buttons), and each showing of the window asks for them several times,
	-- so they're kept until something that they were made of is written, and for at most CONTROLS_MS for what nobody notes.
	local is_closed = false
	local controls_kept, controls_until = nil, 0 --: is(controls_kept, Optional(List(presentations.Control)))
	local controls_reader = changes.create_change_reader(function()
		controls_kept = nil
		noted:record_change("controls")
	end)
	local function controls_now()
		--: returns(List(presentations.Control))
		noted:record_read("controls")
		local kept, now = controls_kept, o.now_ms()
		if kept and now < controls_until then return kept end
		if is_closed then return {} end
		local made = changes.track_reads(controls_reader, options.controls)
		if not made then return options.controls() end
		controls_kept, controls_until = made, now + CONTROLS_MS
		return made
	end
	local function control(id)
		--: is(id, String)
		--: returns(Optional(presentations.Control))
		for _, one in ipairs(controls_now()) do if one.id == id then return one end end
		return nil
	end
	local function nothing()
		--: returns(elements.Element)
		return { discriminator = "drawing", width = 1, height = 1, draw = function() end, draw_arguments = {} }
	end

	-- Beside the window ---------------------------------------------------------------------------------------------

	-- The gestures on a control, according to the bindings.
	local function hint_of(key)
		--: is(key, String)
		--: returns(String)
		local word, out = key:match("^%a+") or key, {}
		--: is(out, List(String))
		for _, how in ipairs({ "drag", "click" }) do
			for _, one in ipairs(o.bindings.bindings_by_input["thing " .. word .. ":" .. how] or {}) do out[#out + 1] = o.hands[one.id] end
		end
		return table.concat(out, " · ")
	end
	local function text_near(text, is_role)
		--: is(text, String)
		--: is(is_role, controls.ControlProperties)
		--: returns(elements.Element)
		local colors = colors_now()
		return { discriminator = "group", layout_manager = PADDED, control = is_role, children = { { discriminator = "drawing", width = 0, height = 0, draw = plate, draw_arguments = { colors.background_color, colors.border_color, colors.corner_radius_px }, background_corner_radius = colors.corner_radius_px }, { discriminator = "text", text = text, style = person.get_text_style(14), color = colors.text_color, text_halo = colors.text_halo, is_single_line = true } } }
	end
	local function handle()
		--: returns(elements.Element)
		local now, colors = control("handle"), colors_now()
		if not now then return nothing() end
		return { discriminator = "drawing", width = 26, height = control_height.HEIGHT, draw = dots, draw_arguments = { colors.background_color, colors.border_color, colors.secondary_text_color, colors.active_background_color, colors.corner_radius_px, colors.text_halo and colors.text_halo.color or 0 }, background_corner_radius = colors.corner_radius_px, control = { role = "button", name = now.label, cursor_shape = "grab" } }
	end
	local function name_near()
		--: returns(elements.Element)
		local now, colors = control("name"), colors_now()
		if not now then return nothing() end
		local lines = { { discriminator = "text", text = now.label, style = person.get_text_style(14), color = colors.text_color, text_halo = colors.text_halo, is_single_line = true } } --: is(lines, List(elements.Element))
		local function line(text)
			--: is(text, String)
			--: returns()
			lines[#lines + 1] = { discriminator = "group", layout_manager = WRAPPED, children = { { discriminator = "text", text = text, style = person.get_text_style(12), color = colors.secondary_text_color, text_halo = colors.text_halo } } }
		end
		for _, text in ipairs(now.lines) do line(text) end
		if now.about then line(now.about) end
		return { discriminator = "group", layout_manager = PADDED, control = { role = "button", name = now.label, cursor_shape = "text" }, children = { { discriminator = "drawing", width = 0, height = 0, draw = plate, draw_arguments = { colors.background_color, colors.border_color, colors.corner_radius_px }, background_corner_radius = colors.corner_radius_px }, { discriminator = "group", layout_manager = arranges.create_column_layout(2), children = lines } } }
	end
	local function said_near()
		--: returns(elements.Element)
		local now = control("said")
		if not now then return nothing() end
		return text_near(now.label, { role = "status", name = now.label })
	end
	local function typed_near()
		--: returns(elements.Element)
		local now = control("typed")
		local on, done = now and now.field, now and now.on_editing_finished
		if not now or not on or not done then return nothing() end
		-- At an item it covers the name that it has now.
		local style, colors = person.get_text_style(15), now.at and options.get_theme().opaque or colors_now()
		local ed = typing.prepare_editor(on, style)
		local field = { discriminator = "text", key = "field", text = on.edited_text:text(), style = style, color = colors.text_color, text_halo = colors.text_halo, editor = ed, editor_revision = on:get_edit_revision(), selection_color = colors.selected_text_background_color, selection_outline_color = colors.selected_text_outline_color, caret_color = colors.text_color,
			control = typing.create_text_field_control({ accessible_name = now.label, text_field = on, on_editing_ended = function(how)
				if how == "left" then return end
				local text = on:get_text()
				done(how == "enter" and text ~= "" and text or nil)
			end }) } --: is(field, elements.Element)
		local column = { { discriminator = "text", text = now.label, style = person.get_text_style(12), color = colors.secondary_text_color, text_halo = colors.text_halo, is_single_line = true }, field } --: is(column, List(elements.Element))
		-- What is said about what is typed, such as where it will be saved.
		for _, line in ipairs(now.lines) do
			column[#column + 1] = { discriminator = "group", layout_manager = WRAPPED, control = { role = "status", name = line }, children = { { discriminator = "text", text = line, style = person.get_text_style(12), color = colors.secondary_text_color, text_halo = colors.text_halo } } }
		end
		return { discriminator = "group", layout_manager = PADDED, children = { { discriminator = "drawing", width = 0, height = 0, draw = plate, draw_arguments = { colors.background_color, colors.border_color, colors.corner_radius_px }, background_corner_radius = colors.corner_radius_px },
			{ discriminator = "group", layout_manager = now.is_wide and WIDE_PATH or WIDE, children = { { discriminator = "group", layout_manager = arranges.create_column_layout(4), children = column } } } } }
	end
	local function copy_near()
		--: returns(elements.Element)
		local now, colors = control("copy_path"), colors_now()
		if not now then return nothing() end
		return { discriminator = "drawing", width = 26, height = control_height.HEIGHT, draw = copy_path_sign, draw_arguments = { colors.background_color, colors.border_color, colors.corner_radius_px, colors.active_background_color, colors.text_color, colors.text_halo and colors.text_halo.color or 0, now.is_done and 1 or 0 }, control = { role = "button", name = now.label, cursor_shape = "pointer" } }
	end
	local function info_near()
		--: returns(elements.Element)
		local now, colors = control("info"), colors_now()
		if not now then return nothing() end
		return { discriminator = "drawing", width = 26, height = control_height.HEIGHT, draw = info_sign, draw_arguments = { colors.background_color, colors.border_color, colors.corner_radius_px, colors.active_background_color, colors.text_color, colors.text_halo and colors.text_halo.color or 0 }, background_corner_radius = colors.corner_radius_px, control = { role = "button", name = now.label, cursor_shape = "pointer" } }
	end
	local STANDS = { info = { raw = true, make = info_near }, name = { raw = true, make = name_near }, said = { raw = false, make = said_near }, typed = { raw = false, make = typed_near },
		handle = { raw = true, make = handle }, copy_path = { raw = true, make = copy_near } } --: is(STANDS, Map(String, Stand))
	-- Settings of the content (ui.chooser): the one whose panel is shown, or is to be.
	local open_id = nil --: is(open_id, Optional(String))
	local panel, panel_of = nil, "" --: is(panel, Optional(nears.AttachedPopup))
	-- How far the open panel is scrolled.
	local scrolled = { bar = bars.new() }
	local function open_chooser(id)
		--: is(id, Optional(String))
		--: returns()
		if open_id ~= id then
			-- A panel opens at its top, as a menu does: where the one before it was scrolled to is kept with the window (ui.persistent_state) and would be taken up again.
			scrolled.bar = bars.new()
			scrolled.bar:scroll_to_fraction(0)
		end
		open_id = id
		if panel and panel_of ~= id then
			panel:close()
			panel = nil
		end
		local now = id and control(id)
		local field = now and now.chooser and now.chooser.text_field
		if field then
			field:select(0, field.edited_text:length())
			field:request_focus()
		end
		noted:record_change("open")
	end
	local chooser_nears = {} --: is(chooser_nears, Map(String, Function({ String }, { elements.Element })))
	-- One table, as the function that uses these is at LuaJIT's limit of 60 upvalues.
	-- control_rows_width_limit_px: the width that the rows of buttons were last wrapped at. It's kept while the pointer is on them, so that a change of the window's size, as by zooming, doesn't move a button.
	-- hovered_button_hint_text, dismissed_button_hint_text: the hint of the button that the pointer is on, and the hint that a click has ended. An ended one
	-- doesn't come back until the pointer has left the button, as the button reports its hint again with each movement of the pointer, and Hyprland 0.57.2
	-- sends one after a click.
	local adjacent_control_interaction = { hovered_button_hint_text = nil, dismissed_button_hint_text = state_before_content_replacement and state_before_content_replacement.dismissed_button_hint_text, is_pointer_over_control_rows = state_before_content_replacement ~= nil and state_before_content_replacement.is_pointer_over_control_rows, is_control_row_drag_in_progress = false, scroll_bar_state = bars.new(),
		editing_control_keys = { tools = true, stroke_color = true, fill_color = true, stroke_size = true },
		main_row_width_px = nil, main_row_height_px = nil,
		control_rows_line_width_limit_px = nil, control_rows_width_limit_px = state_before_content_replacement and state_before_content_replacement.control_rows_width_limit_px, released_adjacent_control_popups = state_before_content_replacement and state_before_content_replacement.popups_released_for_replacement_content }
	--: is(adjacent_control_interaction.main_row_width_px, Optional(Number)); is(adjacent_control_interaction.main_row_height_px, Optional(Number))
	--: is(adjacent_control_interaction.control_rows_width_limit_px, Optional(Number)); is(adjacent_control_interaction.control_rows_line_width_limit_px, Optional(Number))
	--: is(adjacent_control_interaction.hovered_button_hint_text, Optional(String)); is(adjacent_control_interaction.dismissed_button_hint_text, Optional(String))
	-- tip_on: the control that the tip belongs to
	local tip_on = nil --: is(tip_on, Optional(String))
	-- tip_ms: when it may appear.
	local tip_ms = 0
	local tip_of = nil --: is(tip_of, Optional(Function({}, { toolbars.SliderTip })))
	-- Says what something of that control is called while the pointer rests on it, as it only shows a sign.
	local function hint_for(id)
		--: is(id, String)
		--: returns(Function({ Optional(String) }, {}))
		return function(hint)
			--: is(hint, Optional(String))
			if hint and hint == adjacent_control_interaction.dismissed_button_hint_text then return end
			adjacent_control_interaction.hovered_button_hint_text, adjacent_control_interaction.dismissed_button_hint_text = hint, nil
			tip_of, tip_on, tip_ms = hint and function() return { text = hint, image = nil } end or nil, id, o.now_ms() + HINT_MS
			noted:record_change("tip")
		end
	end
	-- Where each control begins, from the left edge of the window; and of a row of buttons that doesn't fit, how many do, with what that was found out for.
	local begins, fitting = {}, {} --: is(begins, Map(String, Number)); is(fitting, Map(String, Fitting))
	local function chooser_near(id)
		--: is(id, String)
		--: returns(Function({ String }, { elements.Element }))
		local known = chooser_nears[id]
		if known then return known end
		local function make()
			--: returns(elements.Element)
			noted:record_read("open")
			local now = control(id)
			local chooser = now and now.chooser
			if not now or not chooser then return nothing() end
			local window = inside
			noted:record_read("fits")
			return choosers.create_chooser_button(chooser, { user_preferences = person, colors = colors_now(), is_panel_open = open_id == id, icon_name = now.sign, button_content = options.get_theme().button_content, on_hint_changed = hint_for(id),
				max_button_width_px = window and math.max(LEAST_ROW, window.window.device_width / window.window.scale) - (begins[id] or 0) or nil, toggle_panel = function()
				local new = open_id ~= id and id or nil
				open_chooser(new)
			end })
		end
		chooser_nears[id] = make
		return make
	end
	local function panel_near()
		--: returns(elements.Element)
		noted:record_read("open")
		local now = open_id and control(open_id)
		local chooser = now and now.chooser
		if not chooser then return nothing() end
		local room_w, room_h = nil, nil --: is(room_w, Optional(Number)); is(room_h, Optional(Number))
		if inside then room_w, room_h = inside.window:get_available_size() end
		return choosers.create_chooser_panel(chooser, { user_preferences = person, colors = options.get_theme().panel, is_panel_open = true, toggle_panel = function() open_chooser(nil) end, scroll_bar_state = scrolled.bar,
			max_panel_size = { width = math.min(PANEL_WIDE, room_w or PANEL_WIDE), height = math.floor((room_h or ROOM_HIGH) * PANEL_HIGH) } })
	end
	-- pointer_on_window_controls_x_px: where the pointer is on it, from the top left corner of the window (logical pixels). tip_of: what a slider says about the place under the pointer
	-- turn_wheel(part): the wheel was turned over this part of the toolbar
	local pointer_on_window_controls_x_px, turn_wheel = 0, nil --: is(turn_wheel, Optional(Function({ String }, {})))
	local function toolbar_near(id)
		--: is(id, String)
		--: returns(Function({ String }, { elements.Element }))
		local known = chooser_nears[id]
		if known then return known end
		local function make()
			--: returns(elements.Element)
			local now, win = control(id), inside and inside.window
			local bar, run = now and now.toolbar, now and now.run
			if not bar or not run or not win then return nothing() end
			noted:record_read("fits")
			local at = now and now.at
			return toolbars.create_toolbar_element(bar, { user_preferences = person, colors = colors_now(), width_px = at and math.floor(at.width) or math.max(TOOLBAR, math.floor(win.device_width / win.scale)), run_action = run, on_hovered_tip_changed = function(new)
				tip_of, tip_on, tip_ms = new, id, 0
				noted:record_change("tip")
			end, on_hint_changed = hint_for(id), on_slider_wheel = function(part) if turn_wheel then turn_wheel(part) end end })
		end
		chooser_nears[id] = make
		return make
	end
	local function buttons_near(id)
		--: is(id, String)
		--: returns(Function({ String }, { elements.Element }))
		local known = chooser_nears[id]
		if known then return known end
		local function make()
			--: returns(elements.Element)
			local now = control(id)
			local list, run = now and now.buttons, now and now.run
			local all = list and list() or {}
			if not now or not run or #all == 0 then return nothing() end
			local room, sign = nil, "" --: is(room, Optional(Number))
			local window = inside
			if now.is_cut and window then
				noted:record_read("fits")
				-- The button with everything comes after it.
				room = math.max(LEAST_ROW, window.window.device_width / window.window.scale) - (begins[id] or 0) - AFTER_ROW
				local labels = {} --: is(labels, List(String))
				for i, one in ipairs(all) do labels[i] = one.label end
				sign = ("%d %s "):format(room, options.get_theme().button_content or "icon") .. table.concat(labels, "\0")
				local fit = fitting[id]
				if fit and fit.sign == sign then for i = #all, fit.count + 1, -1 do all[i] = nil end end
				if #all == 0 then return nothing() end
			end
			return buttons.create_button_row({ max_width_px = room, on_visible_count_changed = function(count)
				local new = { sign = sign, count = count } --: is(new, Fitting)
				fitting[id] = new
				noted:record_change("fits")
			end, label = now.label, buttons = all, user_preferences = person, colors = colors_now(), on_button_pressed = run, on_hint_changed = hint_for(id), button_content = options.get_theme().button_content })
		end
		chooser_nears[id] = make
		return make
	end
	-- Of the drawing that is being made: the buttons of one drawing share what they ask the window.
	local find_shown_action_button = function() return nil end --: is(find_shown_action_button, Function({ String }, { Optional(user_interface_controls.UserInterfaceControl) }))
	local describe_shown_action_button = function() return nil end --: is(describe_shown_action_button, Function({ String }, { Optional(buttons.ButtonDescription) }))
	local create_shown_action_button = function() return nil end --: is(create_shown_action_button, Function({ Optional(buttons.ButtonDescription) }, { Optional(user_interface_controls.UserInterfaceControl) }))
	-- Why each action is suggested, found once for each drawing.
	local shown_suggestion_reasons_by_action_id = nil --: is(shown_suggestion_reasons_by_action_id, Optional(Map(String, String)))
	local main_row_size_recording_layout = { measure_intrinsic_widths = function(children)
		return children.get_child(1):measure_intrinsic_widths()
	end, place_children = function(children, available_space)
		local width_px, height_px = children.get_child(1):measure(available_space.width, nil)
		children.get_child(1):set_position(0, 0)
		adjacent_control_interaction.main_row_width_px, adjacent_control_interaction.main_row_height_px = width_px, height_px
		return width_px, height_px
	end } --: is(main_row_size_recording_layout, elements.LayoutManager)
	-- Where the pointer last was on one of the controls beside the window, from the window's top left corner (logical pixels).
	local pointer_on_window_controls_x_px, pointer_on_window_controls_y_px = 0, 0
	local function open_main_row_context_menu(shown_rows)
		--: is(shown_rows, presentations.ControlRowsOfWindow)
		--: returns()
		local marking_menu = popups_of_this_window.marking_menu
		if not marking_menu then return end
		marking_menu:open(pointer_on_window_controls_x_px, pointer_on_window_controls_y_px, false, { { id = "restore_default_buttons", label = "Restore default buttons" } }, function(how)
			if how ~= "run" then return end
			local is_restored, write_error = shown_rows.window_control_rows.main_row_arrangement_editor.restore_default_user_interface_controls()
			if is_restored or not write_error then return end
			if write_error.discriminator == "request rejected" then shown_rows.show_control_row_error(write_error.rejection_message)
			elseif write_error.discriminator == "access revoked" then return end
		end)
	end
	--: ControlRowAreas = { shown_rows = presentations.ControlRowsOfWindow, main_row_area = user_interface_control_areas.UserInterfaceControlArea, suggested_action_row_area = user_interface_control_areas.UserInterfaceControlArea }
	local control_row_areas = nil --: is(control_row_areas, Optional(ControlRowAreas))
	local function report_control_drag_in_progress(is_in_progress)
		--: is(is_in_progress, Boolean)
		--: returns()
		adjacent_control_interaction.is_control_row_drag_in_progress = is_in_progress
	end
	-- The main row next to the window, and above it the suggested actions that aren't in the main row.
	local function control_rows_near()
		--: returns(elements.Element)
		local now = control("actions")
		local shown_rows, run, window = now and now.control_rows_of_window, now and now.run, inside
		if not now or not shown_rows or not run or not window then return nothing() end
		noted:record_read("control rows")
		noted:record_read("fits")
		local describe_action_button = nil --: is(describe_action_button, Optional(Function({ String }, { Optional(buttons.ButtonDescription) })))
		local function describe_current_action_button(action_id)
			--: is(action_id, String)
			--: returns(Optional(buttons.ButtonDescription))
			local current = control("actions")
			local current_rows = current and current.control_rows_of_window
			if not current_rows then return nil end
			local describe = describe_action_button or current_rows.describe_action_buttons()
			describe_action_button = describe
			return describe(action_id)
		end
		local function create_current_action_button(button_description)
			--: is(button_description, Optional(buttons.ButtonDescription))
			--: returns(Optional(user_interface_controls.UserInterfaceControl))
			local current = control("actions")
			local run_action = current and current.run
			if not button_description or not run_action then return nil end
			return o.create_action_button_control({ create_button = buttons.create_button, describe_action_button = function() return button_description end, get_action_button_options = function()
				return { user_preferences = person, colors = colors_now(), on_button_pressed = run_action, on_hint_changed = hint_for("actions"), button_content = options.get_theme().button_content }
			end })
		end
		local areas = control_row_areas
		if not areas or areas.shown_rows.window_control_rows ~= shown_rows.window_control_rows then
			local function redraw_control_rows()
				--: returns()
				noted:record_change("control rows")
			end
			local window_rows = shown_rows.window_control_rows
			local main_row_area, main_row_drop_target = o.create_row_control_area({ row_control_source = window_rows.main_row_control_source, row_arrangement_editor = window_rows.main_row_arrangement_editor, row_accessibility_label = "Actions", does_row_wrap_controls_onto_more_lines = true,
				find_user_interface_control = function(action_id) return find_shown_action_button(action_id) end, redraw_row_control_area = redraw_control_rows, show_row_arrangement_error = shown_rows.show_control_row_error, is_row_kept_unchanged = function() return false end,
				open_row_context_menu = function() open_main_row_context_menu(shown_rows) end, report_control_drag_in_progress = report_control_drag_in_progress, create_empty_row_placeholder_element = function() return text_near("Drag buttons here", { role = "status", name = "Drag buttons here" }) end })
			local function find_current_control_rows()
				--: returns(Optional(presentations.ControlRowsOfWindow))
				local current = control("actions")
				return current and current.control_rows_of_window
			end
			local suggested_action_row = window_rows.create_suggested_action_row({
				read_open_folder_address = function()
					local current_rows = find_current_control_rows()
					return current_rows and current_rows.read_open_folder_address()
				end,
				-- Destructive ones are left to places that don't change, as a pointer that comes back to this row can find another button there.
				can_window_offer_action = function(action_id)
					local current_rows, button_description = find_current_control_rows(), describe_shown_action_button(action_id)
					return current_rows ~= nil and button_description ~= nil and not button_description.is_button_disabled and not button_description.is_destructive
						and not current_rows.has_window_button_outside_control_rows(action_id)
				end,
			})
			-- As they were shown last: what a button says stays as it is for as long as the row is kept.
			local shown_suggested_button_descriptions_by_action_id = {} --: is(shown_suggested_button_descriptions_by_action_id, Map(String, buttons.ButtonDescription))
			local function is_suggested_action_row_kept()
				--: returns(Boolean)
				return adjacent_control_interaction.is_pointer_over_control_rows
			end
			local function describe_suggested_action_button(action_id)
				--: is(action_id, String)
				--: returns(Optional(buttons.ButtonDescription))
				local button_description = describe_shown_action_button(action_id)
				if not button_description then return nil end
				local shown_description = shown_suggested_button_descriptions_by_action_id[action_id]
				if shown_description and is_suggested_action_row_kept() then
					shown_description.is_button_disabled = button_description.is_button_disabled
					return shown_description
				end
				local reasons = shown_suggestion_reasons_by_action_id
				if not reasons then
					reasons = {}
					for _, suggestion in ipairs(suggested_action_row.window_action_suggester.suggest_actions() or {}) do reasons[suggestion.suggested_action_id] = suggestion.suggestion_reason end
					shown_suggestion_reasons_by_action_id = reasons
				end
				local reason, about = reasons[action_id], button_description.description
				if reason then button_description.description = (about and about .. "\n" or "") .. reason end
				shown_suggested_button_descriptions_by_action_id[action_id] = button_description
				return button_description
			end
			local suggested_action_row_area = o.create_row_control_area({ row_control_source = suggested_action_row.suggested_action_control_source, row_arrangement_editor = nil, row_accessibility_label = "Suggested actions", does_row_wrap_controls_onto_more_lines = false, max_shown_control_count = suggested_action_row.max_shown_suggested_action_count, drop_target_of_row_below = main_row_drop_target, report_control_drag_in_progress = report_control_drag_in_progress,
				find_user_interface_control = function(action_id)
					local current_rows = find_current_control_rows()
					if not current_rows or current_rows.has_window_button_outside_control_rows(action_id) then return nil end
					-- One that was dragged into the main row leaves this one at once.
					local main_row = window_rows.main_row_control_source.read_control_source_snapshot()
					for _, main_row_action_id in ipairs(main_row and main_row.supplied_control_ids or {}) do
						if main_row_action_id == action_id then return nil end
					end
					return create_shown_action_button(describe_suggested_action_button(action_id))
				end, redraw_row_control_area = redraw_control_rows, show_row_arrangement_error = shown_rows.show_control_row_error, is_row_kept_unchanged = is_suggested_action_row_kept })
			local new_areas = { shown_rows = shown_rows, main_row_area = main_row_area, suggested_action_row_area = suggested_action_row_area } --: is(new_areas, ControlRowAreas)
			areas, control_row_areas = new_areas, new_areas
		end
		describe_shown_action_button, create_shown_action_button = describe_current_action_button, create_current_action_button
		shown_suggestion_reasons_by_action_id = nil
		find_shown_action_button = function(action_id) return create_current_action_button(describe_current_action_button(action_id)) end
		-- Wherever the rows begin: rows that don't fit beside the controls before them start a new line.
		local held_control_rows_width_limit_px = adjacent_control_interaction.is_pointer_over_control_rows and adjacent_control_interaction.control_rows_width_limit_px or nil
		local available_width_px = held_control_rows_width_limit_px or math.max(LEAST_ROW, window.window.device_width / window.window.scale) - AFTER_ROW
		adjacent_control_interaction.control_rows_width_limit_px = available_width_px
		-- The controls for editing, which follow the rows, start a new line beyond this width.
		adjacent_control_interaction.control_rows_line_width_limit_px = available_width_px + AFTER_ROW
		local row_elements = {} --: is(row_elements, List(elements.Element))
		-- While the content is edited, the tools are what is offered.
		local suggested_action_row_element = not shown_rows.is_window_content_being_edited and areas.suggested_action_row_area.create_control_area_element(available_width_px) or nil
		if suggested_action_row_element then
			if suggested_action_row_element.discriminator == "group" then
				if #suggested_action_row_element.children > 0 then row_elements[#row_elements + 1] = suggested_action_row_element end
			else row_elements[#row_elements + 1] = suggested_action_row_element end
		end
		local main_row_element = areas.main_row_area.create_control_area_element(available_width_px)
		if main_row_element then row_elements[#row_elements + 1] = { discriminator = "group", key = "main row", layout_manager = main_row_size_recording_layout, children = { main_row_element } } end
		if #row_elements == 0 then return nothing() end
		local control_rows_element = { discriminator = "group", layout_manager = CONTROL_ROWS, children = row_elements } --: is(control_rows_element, elements.Element)
		-- A popup can't be higher than the screen.
		local _, max_popup_height_px = window.window:get_available_popup_size(true)
		if not max_popup_height_px then return control_rows_element end
		return o.create_height_limited_scrolling_element(control_rows_element, max_popup_height_px, arranges.scrolling_list_layout, adjacent_control_interaction.scroll_bar_state)
	end
	-- What the control under the pointer does, and the path of the thing for those that are about it. It has a popup of its own, and only the pointer's rest brings it up: nothing that can be pressed moves because of it.
	local function say_hint(key, is_said)
		--: is(key, String); is(is_said, Boolean)
		--: returns()
		if is_said and HINTED[key] then
			tip_of, tip_on, tip_ms = function()
				local name, hint = control("name"), hint_of(key)
				local more = key ~= "handle" and key ~= "info" and name and name.more or nil
				return { text = more and more .. "\n" .. hint or hint, image = nil }
			end, key, o.now_ms() + HINT_MS
		elseif tip_on == key then tip_of = nil end
		noted:record_change("tip")
	end
	local function create_window_path_popup_of_this_window(find_window_name_control_box, is_window_path_popup_blocked, open_popup)
		--: is(find_window_name_control_box, Function({}, { Optional(popups.DeviceRect) })); is(is_window_path_popup_blocked, Function({}, { Boolean }))
		--: is(open_popup, Function({ Function({ String }, { elements.Element }), popups.DeviceRect, nears.PointerEventCallback }, { Optional(nears.AttachedPopup) }))
		--: returns(window_path_popups.WindowPathPopup)
		return o.create_window_path_popup({ get_now_ms = o.now_ms, window_path_popup_delay_ms = HINT_MS, window_path_popup_control_id = "window_path_popup", popup_user_preferences = person, get_popup_colors = colors_now, find_window_name_control_box = find_window_name_control_box, is_window_path_popup_blocked = is_window_path_popup_blocked, open_popup_beside_window_name = open_popup,
			get_window_name_label = function()
				local name = control("name")
				return name and name.label or nil
			end, get_window_name_hint = function() return hint_of("name") end, list_window_path_folder_links = function()
				local name = control("name")
				local list = name and name.list_parent_folder_links
				local folder_links = list and list() or nil
				return folder_links and folder_links[1] and folder_links or nil
			end, press_window_name = function(input)
				options.press(input, false, { pointer_x = nil, pointer_y = nil, is_button_pressed = false, control_id = "name" })
			end })
	end
	-- What another program asks about the thing: who asks, its question, and the buttons that answer, if anybody still waits.
	local function ask_near()
		--: returns(elements.Element)
		local now, colors = control("ask"), colors_now()
		if not now then return nothing() end
		local lines = { { discriminator = "text", text = now.label, style = person.get_text_style(12), color = colors.secondary_text_color, text_halo = colors.text_halo, is_single_line = true } } --: is(lines, List(elements.Element))
		for _, text in ipairs(now.lines) do lines[#lines + 1] = { discriminator = "group", layout_manager = WRAPPED, children = { { discriminator = "text", text = text, style = person.get_text_style(14), color = colors.text_color, text_halo = colors.text_halo } } } end
		local all = { { discriminator = "group", layout_manager = PADDED, control = { role = "status", name = now.label .. (now.lines[1] and ": " .. now.lines[1] or "") }, children = { { discriminator = "drawing", width = 0, height = 0, draw = plate, draw_arguments = { colors.background_color, colors.border_color, colors.corner_radius_px }, background_corner_radius = colors.corner_radius_px }, { discriminator = "group", layout_manager = arranges.create_column_layout(2), children = lines } } } } --: is(all, List(elements.Element))
		local list = now.buttons
		if list and #list() > 0 then all[2] = buttons_near("ask")("ask") end
		return { discriminator = "group", layout_manager = arranges.create_row_layout(GAP), children = all }
	end
	STANDS.ask = { raw = false, make = ask_near }
	STANDS.loses = { raw = false, make = function()
		local now = control("loses")
		return now and text_near(now.label, { role = "status", name = now.label }) or nothing()
	end }
	-- The tab under the pointer.
	local tab_over = nil --: is(tab_over, Optional(Number))
	local function tabs_near()
		--: returns(elements.Element)
		noted:record_read("tab")
		local now = control("tabs")
		local tabs = now and now.tabs
		if not now or not tabs then return nothing() end
		local all = {} --: is(all, List(tab_strips.Tab))
		for i, one in ipairs(tabs) do all[i] = { label = one.label, is_active = one.is_active, is_unsaved = one.is_unsaved } end
		return tab_strips.create_tab_strip({ label = now.label, tabs = all, user_preferences = person, colors = colors_now(), hovered_tab_index = tab_over, on_tab_selected = function(i)
			local one = tabs[i]
			if one then one.activate() end
		end, on_tab_closed = function(i)
			local one = tabs[i]
			if one then one.close() end
		end, on_tab_dragged = function(i)
			local one = tabs[i]
			if one then one.drag() end
		end, on_hovered_tab_changed = function(i)
			if tab_over == i then return end
			tab_over = i
			noted:record_change("tab")
		end })
	end
	STANDS.tabs = { raw = false, make = tabs_near }
	local function tipped(ask, colors)
		--: is(ask, Optional(Function({}, { toolbars.SliderTip }))); is(colors, markings.ControlColors)
		--: returns(elements.Element)
		if not ask then return nothing() end
		local tip, lines = ask(), {} --: is(lines, List(elements.Element))
		local picture = tip.image
		if picture and inside then
			local w, h = picture.width / inside.window.scale, picture.height / inside.window.scale
			lines[1] = { discriminator = "group", layout_manager = arranges.create_row_layout(0), children = { { discriminator = "drawing", width = w, height = h, draw = function(list) list:shape({ x = 0, y = 0, width = w, height = h }, { discriminator = "image", image = picture, x = 0, y = 0, width = w, height = h }) end, draw_arguments = {} } } }
		end
		for text in tip.text:gmatch("[^\n]+") do lines[#lines + 1] = { discriminator = "group", layout_manager = WRAPPED, children = { { discriminator = "text", text = text, style = person.get_text_style(13), color = colors.text_color, text_halo = colors.text_halo } } } end
		return { discriminator = "group", layout_manager = PADDED, control = { role = "tooltip", name = tip.text }, children = { { discriminator = "drawing", width = 0, height = 0, draw = plate, draw_arguments = { colors.background_color, colors.border_color, colors.corner_radius_px }, background_corner_radius = colors.corner_radius_px }, { discriminator = "group", layout_manager = arranges.create_column_layout(4), children = lines } } }
	end
	local function tip_near()
		--: returns(elements.Element)
		noted:record_read("tip")
		return tipped(tip_of, colors_now())
	end
	local hovered = nil --: is(hovered, Optional(way.Hovered))
	local function hover_near()
		--: returns(elements.Element)
		noted:record_read("hover")
		local one = hovered
		if not one then return nothing() end
		local small, text, count = one.small, "", 0
		if not small.picture then
			for line in (small.text or ""):sub(1, HOVER_BYTES):gsub("[\192-\255][\128-\191]*$", ""):gmatch("[^\n]+") do
				count = count + 1
				if count <= HOVER_LINES then text = text .. line .. "\n" end
			end
		end
		-- It covers the text of other rows, so it's opaque whatever the settings say.
		return tipped(function() return { text = text, image = small.picture } end, options.get_theme().opaque)
	end
	-- What isn't in o.beside isn't shown, except what is said and asked, which is where the name is.
	local sides = { said = "bottom_left", typed = "bottom_left", tabs = "tabs" } --: is(sides, Map(String, String))
	for _, one in ipairs(o.beside) do
		sides[one.id] = one.side
		if one.id == "name" then sides.said, sides.typed = one.side, one.side end
	end
	local function stand()
		--: returns(List(besides.AdjacentControl))
		local out = {} --: is(out, List(besides.AdjacentControl))
		noted:record_read("open")
		-- The open panel hangs down over what is below a small window, whose surfaces the desktop may stack above it.
		local open_side = open_id and (sides[open_id] or "top_left") or "bottom_left"
		local is_covered = open_side:find("^top") ~= nil
		local place = {} --: is(place, Map(String, Number))
		for i, one in ipairs(o.beside) do place[one.id] = i end
		-- The row above the tab strip comes once the strip is there: it's opened where it belongs, as Hyprland 0.57.2 goes on sending the pointer to where a popup was before it was moved.
		local strip = not o.tabs_above() and control("tabs") ~= nil and popups_of_this_window.adjacent_controls and popups_of_this_window.adjacent_controls:find_attached_popup("tabs")
		local waits = control("tabs") ~= nil and not o.tabs_above() and not (strip and strip:get_box())
		for _, one in ipairs(controls_now()) do
			if waits and not one.at and sides[one.id] == "top_left" then continue end
			local how, side = STANDS[one.id], one.at and ((one.buttons or one.id == "said") and "below" or "over_bottom") or sides[one.id]
			if side and not (is_covered and side:find("^bottom")) then out[#out + 1] = { key = one.id, placement = side, anchor_box = one.at, create_content = how and how.make or one.control_rows_of_window and control_rows_near or one.toolbar and toolbar_near(one.id) or one.buttons and buttons_near(one.id) or chooser_near(one.id), receives_raw_pointer_input = how ~= nil and how.raw, is_always_visible = one.is_kept or one.id == open_id } end
		end
		local last = place.name or 0
		table.sort(out, function(a, b) return (place[a.key] or last) < (place[b.key] or last) end)
		return out
	end

	local function with(given)
		--: is(given, ui_windows.WindowContext)
		--: returns(ui_windows.WindowExtension)
		inside = given
		local win = given.window
		-- surface: picks which one of the look's it is.
		local function create_attached_popup_options(root, place, pointer, surface, only_shown_element_path)
			--: is(root, Function({ String }, { elements.Element }))
			--: is(place, nears.AttachedPopupPlacement)
			--: is(pointer, Optional(nears.PointerEventCallback))
			--: is(surface, Function({ seens.Backdrop }, { List(kinds.Effect) }))
			--: returns(nears.AttachedPopupOptions)
			return { window = win, copy_text = given.copy_text, user_preferences = person, now_ms = given.now_ms, ui_state = beside_kept:get_scoped_state("near " .. tostring(root)), create_content = root, placement = place, set_cursor_shape = given.set_cursor_shape, on_pointer_event = pointer, only_shown_element_path = only_shown_element_path, get_backdrop_effects = function() return surface(options.get_theme().backdrop) end }
		end
		local function open_near(root, place, pointer, surface, only_shown_element_path)
			--: is(root, Function({ String }, { elements.Element }))
			--: is(place, nears.AttachedPopupPlacement)
			--: is(pointer, Optional(nears.PointerEventCallback))
			--: is(surface, Function({ seens.Backdrop }, { List(kinds.Effect) }))
			--: returns(Optional(nears.AttachedPopup))
			local near, why = nears.open(create_attached_popup_options(root, place, pointer, surface, only_shown_element_path))
			if why and why ~= "what it belongs to isn't shown yet" then o.log(why) end
			return near
		end
		-- The marking menu may lie across monitors like the bars: its entries are in directions from the pointer, so it has to stay there.
		-- Everything else that opens is read as a whole, and stays on one monitor.
		local marks = markings.new({ user_preferences = person, get_colors = function() return options.get_theme().marking end, now_ms = given.now_ms, open_popup = function(root, x, y, pointer)
			return open_near(root, { anchor_rect = { x = x * win.scale, y = y * win.scale, width = 1, height = 1 }, anchor = "center", gravity = "center", constraint_adjustments = { "slide_x", "slide_y" }, can_span_monitors = true }, pointer, function(all) return all.marking end)
		end })
		popups_of_this_window.marking_menu = marks
		local shown_now = besides.new({ gap_px = GAP, list_controls = stand, now_ms = given.now_ms, has_open_popup = function() return adjacent_control_interaction.is_control_row_drag_in_progress or open_id ~= nil or marks:is_open() or control("typed") ~= nil or popups_of_this_window.window_path_popup ~= nil and popups_of_this_window.window_path_popup.find_open_window_path_popup() ~= nil end, find_inner_row = function(control)
			-- The tab strip and the controls above the window are two rows.
			if control.anchor_box then return nil end
			if control.placement == "tabs" then return o.tabs_above() and "top_left" or nil end
			return control.placement == "top_left" and not o.tabs_above() and "tabs" or nil
		end, compute_popup_placement = function(request)
			local control, before, above, no_room, past, is_back = request.control, request.previous_box, request.inner_row_box, request.has_no_room_beyond_inner_row, request.previous_lines_box, request.is_on_other_side
			local at, box, scale = SIDES[control.placement] or {}, control.anchor_box, win.scale
			local anchor, gravity, dx, dy = at[1] or "bottom", at[2] or "bottom", 0, 0 --: is(gravity, popups.PopupAlignment)
			if before and box then
				-- Away from that edge of the box.
				dy = (control.placement == "below" and before.y + before.height + GAP * scale or before.y - GAP * scale) - (box.y + box.height) * scale
			elseif before then
				-- An offset from the same corner of the window that the one before has.
				local gap = GAP * scale
				-- In a row that went to the other side of the rows between it and the window, the edges that are toward those are in a line.
				if above and no_room then gravity = AT_BOTTOM[gravity] or AT_TOP[gravity] or gravity end
				if gravity:find("left") then dx = before.x - gap - (anchor:find("right") and win.device_width or 0) else dx = before.x + before.width + gap - (anchor:find("right") and win.device_width or 0) end
				dy = gravity:find("top") and before.y + before.height - (anchor:find("top") and 0 or win.device_height) or before.y - (anchor:find("top") and 0 or win.device_height)
			end
			-- The tab strip and the controls above the window are two rows: the outer one begins above the inner one.
			local inner = nil --: is(inner, Optional(popups.DeviceRect))
			if not before and not box and not past and control.placement == "tabs" and o.tabs_above() then
				for _, other in ipairs(controls_now()) do
					local near = sides[other.id] == "top_left" and popups_of_this_window.adjacent_controls and popups_of_this_window.adjacent_controls:find_attached_popup(other.id)
					local its = near and near:get_box()
					if its and (not inner or its.y < inner.y) then inner = its end
				end
			elseif not before and not box and not past and control.placement == "top_left" and not o.tabs_above() then
				local near = popups_of_this_window.adjacent_controls and popups_of_this_window.adjacent_controls:find_attached_popup("tabs")
				inner = near and near:get_box()
			end
			if inner then dy = inner.y - GAP * scale end
			-- A line of its own begins where its row does, beyond what the row has: away from the window, which for a row that had no room below the window is upward.
			if past and not box and (gravity:find("top") or gravity:find("bottom")) then
				local from, gap = anchor:find("top") and 0 or anchor:find("bottom") and win.device_height or win.device_height / 2, GAP * scale
				dx = 0
				if ((gravity:find("top") ~= nil) ~= (above ~= nil and no_room)) ~= is_back then gravity, dy = AT_TOP[gravity] or gravity, past.y - gap - from
				else gravity, dy = AT_BOTTOM[gravity] or gravity, past.y + past.height + gap - from end
			end
			-- The first control on a side keeps the same gap from the window, as the compositor draws its border outside of the window. Those that lie over the content don't.
			if not before and not box and not past and not above and not inner and control.placement ~= "over_bottom" then
				if anchor:find("top") and gravity:find("top") then dy = -GAP * scale
				elseif anchor:find("bottom") and gravity:find("bottom") then dy = GAP * scale
				elseif gravity:find("right") then dx = GAP * scale
				elseif gravity:find("left") then dx = -GAP * scale end
			end
			if above and not before and not past and gravity:find("top") then
				-- Above the window: with no room beyond the row between, it goes over the content below that.
				if no_room then gravity, dy = AT_BOTTOM[gravity] or gravity, above.y + above.height + GAP * scale end
			elseif above and not before and not past then
				local gap = GAP * scale
				-- At the edge of the screen, the one above it lies over the content, and then this one goes above that.
				if no_room or above.y + above.height <= win.device_height + 1 then gravity, dy = AT_TOP[gravity] or gravity, above.y - win.device_height - gap
				else
					return { anchor_rect = { x = 0, y = 0, width = win.device_width, height = win.device_height }, anchor = anchor, gravity = gravity, offset_x = 0, offset_y = above.y + above.height - win.device_height + gap, constraint_adjustments = { "slide_x", "slide_y" }, can_span_monitors = true }
				end
			end
			return { anchor_rect = box and { x = box.x * scale, y = box.y * scale, width = box.width * scale, height = box.height * scale } or { x = 0, y = 0, width = win.device_width, height = win.device_height }, anchor = anchor, gravity = gravity, offset_x = dx, offset_y = dy, constraint_adjustments = { "slide_x", "slide_y" }, can_span_monitors = true }
		end, on_popup_placement_chosen = function(request, placement)
			-- Only a control beside the previous one begins farther right than its row.
			local is_beside_previous_control = request.previous_box ~= nil and request.control.anchor_box == nil
			local control_start_x_logical_px = is_beside_previous_control and placement.anchor:find("left") and (placement.offset_x or 0) / win.scale or 0
			if begins[request.control.key] ~= control_start_x_logical_px then
				begins[request.control.key] = control_start_x_logical_px
				noted:record_change("fits")
			end
		end, released_adjacent_control_popups = adjacent_control_interaction.released_adjacent_control_popups, replace_popup_content = function(adjacent_control, previous_popup, pointer, only_shown_element_path)
			-- The placement isn't used.
			return nears.replace_popup_content(previous_popup, create_attached_popup_options(adjacent_control.create_content, previous_popup.placement, pointer, function(all) return all.menu end, only_shown_element_path))
		end, find_adjacent_control_line_width_limit_px = function(adjacent_control)
			return adjacent_control_interaction.editing_control_keys[adjacent_control.key] and adjacent_control_interaction.control_rows_line_width_limit_px or nil
		end, find_next_adjacent_control_anchor_size_px = function(adjacent_control)
			if adjacent_control.key ~= "actions" then return nil, nil end
			return adjacent_control_interaction.main_row_width_px, adjacent_control_interaction.main_row_height_px
		end, open_popup = function(control, place, pointer, only_shown_element_path) return open_near(control.create_content, place, pointer, function(all) return all.menu end, only_shown_element_path) end, on_pointer_event = function(what, key, x, y, window_event)
			local word = key:match("^%a+") or key
			if what == "enter" or what == "leave" then
				if key == "actions" then
					adjacent_control_interaction.is_pointer_over_control_rows = what == "enter"
					noted:record_change("control rows")
				end
				local shows_path = popups_of_this_window.window_path_popup ~= nil and popups_of_this_window.window_path_popup.notify_control_hover_changed(key, what == "enter")
				if HINTED[key] then say_hint(key, what == "enter" and not shows_path) end
				return
			end
			-- The folder that has what the window shows, which Shift and the middle button on the name go to.
			local function find_folder_link_of_window_name()
				--: returns(Optional(presentations.ParentFolderLink))
				local name = key == "name" and control("name") or nil
				local list = name and name.list_parent_folder_links
				local folder_links = list and list() or nil
				return folder_links and folder_links[#folder_links] or nil
			end
			local held = window_event and window_event.discriminator == "pointer_button" and window_event or nil
			if what == "over" then pointer_on_window_controls_x_px, pointer_on_window_controls_y_px = x, y end
			local event = { pointer_x = x, pointer_y = y, is_button_pressed = false, control_id = key } --: is(event, bindings.CommandEvent)
			if HINTED[key] and (what == "drag" or what == "click") then say_hint(key, false) end
			if what == "other_press" then
				if key == "name" and held and held.button == 3 then
					if popups_of_this_window.window_path_popup then popups_of_this_window.window_path_popup.close_window_path_popup() end
					options.press("right:down", false, event)
				elseif held and held.button == 2 then
					local folder = find_folder_link_of_window_name()
					if folder then
						say_hint(key, false)
						if popups_of_this_window.window_path_popup then popups_of_this_window.window_path_popup.close_window_path_popup() end
						folder.show_linked_folder("new_tab")
					end
				end
				return
			end
			if key == "name" and (what == "drag" or what == "click") and popups_of_this_window.window_path_popup then popups_of_this_window.window_path_popup.close_window_path_popup() end
			if what == "click" and held and held.is_shift_pressed then
				local folder = find_folder_link_of_window_name()
				if folder then return folder.show_linked_folder("new_window") end
			end
			if what == "click" or what == "drag" then
				local is_taken = options.press(word .. (what == "click" and held and held.is_ctrl_pressed and key == "name" and ":ctrl+click" or ":" .. what), false, event)
				-- From here on, the compositor has the pointer. If the window is moved in another way instead, the pressed element has to stay, because removing it would count as releasing the button.
				local adjacent_controls = popups_of_this_window.adjacent_controls
				if what == "drag" and is_taken and adjacent_controls and not stays_here then adjacent_controls:cancel_press() end
				stays_here = false
			end
		end })
		popups_of_this_window.adjacent_controls = shown_now
		-- The panel hangs from its control, over the content, so that what was pressed stays visible.
		local function show_panel()
			local id = open_id
			if id and not panel then
				local button = shown_now:find_attached_popup(id)
				local box = button and button:get_box() or nil
				if sides[id] and not box then return end
				local is_low = (sides[id] or ""):find("^bottom") ~= nil
				panel, panel_of = open_near(panel_near, { anchor_rect = { x = 0, y = 0, width = win.device_width, height = win.device_height }, anchor = is_low and "bottom_left" or "top_left", gravity = is_low and "top_right" or "bottom_right", offset_x = box and box.x or 0, offset_y = (is_low and -GAP or GAP) * win.scale, constraint_adjustments = { "slide_x", "slide_y" } }, nil, function(all) return all.panel end), id
			end
			if panel then panel:draw_if_changed() end
		end
		-- Below the row of the name, the copy button and the other information; above it where the row lies over the content, as there is no room below the window then. box: the control's.
		local function place_popup_beyond_window_name_row(box, x)
			--: is(box, popups.DeviceRect); is(x, Number)
			--: returns(nears.AttachedPopupPlacement)
			local at = math.max(0, math.min(win.device_width - 1, x))
			local is_over, top, bottom = box.y < win.device_height - 1, box.y, box.y + box.height
			for _, other in ipairs({ "copy_path", "info", "name", "said" }) do
				local beside_it = shown_now:find_attached_popup(other)
				local its = beside_it and beside_it:get_box()
				if its then top, bottom = math.min(top, its.y), math.max(bottom, its.y + its.height) end
			end
			return { anchor_rect = { x = at, y = win.device_height - 1, width = 1, height = 1 }, anchor = "bottom_left", gravity = is_over and "top_right" or "bottom_right", offset_x = x - at, offset_y = is_over and top - win.device_height - GAP * win.scale or bottom - win.device_height + GAP * win.scale, constraint_adjustments = { "flip_y", "slide_x" } }
		end
		popups_of_this_window.window_path_popup = create_window_path_popup_of_this_window(function()
			local near = shown_now:find_attached_popup("name")
			return near and near:get_box() or nil
		end, function() return open_id ~= nil or marks:is_open() or control("typed") ~= nil end,
			function(create_content, box, pointer) return open_near(create_content, place_popup_beyond_window_name_row(box, box.x), pointer, function(all) return all.menu end) end)
		local tip, tip_x, moved_at = nil, 0, 0 --: is(tip, Optional(nears.AttachedPopup))
		local tip_id = nil --: is(tip_id, Optional(String))
		local function bar_now()
			--: returns(Optional(String), Optional(toolbars.Toolbar))
			for _, one in ipairs(controls_now()) do if one.toolbar then return one.id, one.toolbar end end
			return nil, nil
		end
		-- Above the control, at the pointer.
		local function show_tip()
			if not tip_of and not tip then return end
			local id = tip_on
			local near = id and shown_now:find_attached_popup(id)
			local box = near and near:get_box()
			if not near then tip_of = nil end
			-- While a button is also shown by itself, under the pointer, a tip beside its row would be away from the pointer, and could cover that button.
			if not tip_of or not box or id == shown_now:find_control_key_with_repeat_click_popup() then
				if tip then tip:close() end
				tip = nil
				return
			end
			-- What is said already may change at once.
			if not tip and o.now_ms() < tip_ms then return end
			local x = id and HINTED[id] and box.x or pointer_on_window_controls_x_px * win.scale
			local at = math.max(0, math.min(win.device_width - 1, x))
			local place = { anchor_rect = { x = at, y = 0, width = 1, height = win.device_height }, anchor = "bottom", gravity = "top", offset_x = x - at, offset_y = box.y - win.device_height - GAP * win.scale, constraint_adjustments = { "slide_x", "slide_y" } } --: is(place, nears.AttachedPopupPlacement)
			-- At the top of the screen it would cover its own button. Then it is as far below the edge of the window as it would be above it.
			if box.y < 0 then place = { anchor_rect = { x = at, y = 0, width = 1, height = 1 }, anchor = "top", gravity = "top", offset_x = 0, offset_y = box.y - GAP * win.scale, constraint_adjustments = { "flip_y", "slide_x", "slide_y" } } end
			-- Below the handle, so that neither covers the other, whichever edge of the screen is near.
			if id == "handle" then place = { anchor_rect = { x = win.device_width - 1, y = 0, width = 1, height = 1 }, anchor = "top_left", gravity = "bottom_right", offset_x = box.x - win.device_width + 1, offset_y = box.y + box.height + GAP * win.scale, constraint_adjustments = { "slide_x", "slide_y" } } end
			if id == "name" or id == "copy_path" or id == "info" then place = place_popup_beyond_window_name_row(box, x) end
			if tip and (tip.is_closed or tip_id ~= id) then
				tip:close()
				tip = nil
			end
			tip_id = id
			if not tip then tip = open_near(tip_near, place, nil, function(all) return all.menu end) elseif tip_x ~= x then tip:set_placement(place) end
			tip_x = x
			if tip then tip:draw_if_changed() end
		end
		-- hover_ms: when the preview of what lies at hover_x, hover_y is due (logical pixels); nil: the pointer didn't move there since something was done.
		local buttons_down = 0
		local hover, hover_ms, hover_x, hover_y = nil, nil, 0, 0 --: is(hover, Optional(nears.AttachedPopup)); is(hover_ms, Optional(Number))
		local function end_hover()
			hover_ms, hovered = nil, nil
			if hover then hover:close() end
			hover = nil
		end
		local function hover_at(x, y)
			--: is(x, Number); is(y, Number)
			--: returns()
			if buttons_down > 0 or open_id or not options.hover then return end
			local before = hovered
			if before then
				local now = options.hover(given.list_element_paths_at(x, y))
				if now and now.key == before.key then return end
				end_hover()
			end
			hover_ms, hover_x, hover_y = o.now_ms() + HOVER_MS, x, y
		end
		local function show_hover()
			if open_id or marks:is_open() or hover and hover.is_closed then return end_hover() end
			local due = hover_ms
			if due and o.now_ms() >= due then
				hover_ms = nil
				hovered = options.hover and options.hover(given.list_element_paths_at(hover_x, hover_y)) or nil
				noted:record_change("hover")
				if hovered then
					hover = open_near(hover_near, { anchor_rect = { x = math.max(0, math.min(win.device_width - 1, math.floor(hover_x * win.scale))), y = math.max(0, math.min(win.device_height - 1, math.floor(hover_y * win.scale))), width = 1, height = 1 }, anchor = "bottom_right", gravity = "bottom_right",
						offset_x = HOVER_GAP * win.scale, offset_y = HOVER_GAP * win.scale, constraint_adjustments = { "flip_x", "flip_y", "slide_x", "slide_y" }, is_pointer_transparent = true }, nil, function() return {} end)
				end
			end
			if hover then hover:draw_if_changed() end
		end
		-- Whether they rest because nothing was done, and not because of typing.
		local rests_idle = false
		local function rests_in()
			--: returns(Optional(Number))
			if not shown_now.are_controls_visible or not shown_now.is_pointer_over_content or shown_now.hovered_control_key or shown_now.pressed_control or open_id then return nil end
			local _, bar = bar_now()
			return bar and bar.is_idle_hidden() and math.max(0, moved_at + IDLE - o.now_ms()) or nil
		end
		-- Transparent parts let the pointer through (way.taken). While the controls are shown, the resize border takes it, too. Recomputed after SETTLED_MS without changes, or while it changes if that's cheap, but immediately when the whole window or the
		-- border is affected.
		local took_ms, computed_at = 0, 0
		local function take_pointer()
			--: returns()
			local w, h = math.floor(win.device_width / win.scale), math.floor(win.device_height / win.scale)
			local look = options.get_theme()
			local where = not marks:is_open() and not given.has_pointer_overlay() and look.through and way.get_input_region(view, look, w, h) or nil
			local has_edges = shown_now.are_controls_visible
			local now = where and (where.says or ("%d %d %d"):format(given.get_draw_count(), w, h)) or ""
			if now ~= wants_taken then wants_taken, wanted_since = now, o.now_ms() end
			local is_new = wants_taken ~= taken and (not where or o.now_ms() >= wanted_since + SETTLED_MS or took_ms <= CHEAP_MS and o.now_ms() >= computed_at + AGAIN_MS)
			if not is_new and (has_edges == had_edges or not places) then return end
			had_edges = has_edges
			if is_new then
				taken = wants_taken
				local began = o.now_ms()
				if not where then places = nil
				elseif where.rects then
					places = where.rects()
					computed_at = o.now_ms()
					took_ms = computed_at - began
				elseif where.is_part then
					local all = {} --: is(all, List(lists.LogicalRect))
					local is_part, around = where.is_part, options.around
					for _, one in ipairs(given.list_element_boxes(function(path) return is_part(path) or around ~= nil and around.is_part(path) end)) do
						local x0, y0, x1, y1 = math.max(0, math.floor(one.x)), math.max(0, math.floor(one.y)), math.min(w, math.ceil(one.x + one.width)), math.min(h, math.ceil(one.y + one.height))
						if x1 > x0 and y1 > y0 then all[#all + 1] = { x = x0, y = y0, width = x1 - x0, height = y1 - y0 } end
					end
					places = all
				else
					local list = given.get_display_list()
					-- In a large window, half the resolution is exact enough, and takes a quarter of the time.
					local by = win.device_width * win.device_height > HALVED_FROM and 2 or 1
					places = list and opaque_regions.find_input_rectangles(o.picture_of(list, math.ceil(win.device_width / by), math.ceil(win.device_height / by), win.scale / by), win.scale / by, MOST_PLACES)
					-- Without this, a window in which nothing is visible couldn't be reached with the pointer.
					if places and #places == 0 then places = nil end
					computed_at = o.now_ms()
					took_ms = computed_at - began
				end
			end
			local rects = nil --: is(rects, Optional(List(lists.LogicalRect)))
			if places then
				local all = {} --: is(all, List(lists.LogicalRect))
				for i, one in ipairs(places) do all[i] = one end
				rects = all
			end
			if rects and has_edges then
				local rects = rects
				local function add(x, y, wide, high)
					--: is(x, Number); is(y, Number); is(wide, Number); is(high, Number)
					--: returns()
					local one = { x = x, y = y, width = wide, height = high } --: is(one, lists.LogicalRect)
					rects[#rects + 1] = one
				end
				add(0, 0, w, EDGES)
				add(0, h - EDGES, w, EDGES)
				add(0, 0, EDGES, h)
				add(w - EDGES, 0, EDGES, h)
			end
			if rects then win:set_input_region(rects) else win:reset_input_region() end
		end
		-- Something is dragged over a control beside the window: a tab or a file over the strip or the others joins the window's tabs.
		local function drag_beside(e)
			--: is(e, windows.DataDragEvent)
			--: returns(Boolean)
			local drops, on, index = options.drop_beside, nil, nil --: is(on, Optional(nears.AttachedPopup)); is(index, Optional(Number))
			for _, other in ipairs(controls_now()) do
				local near = shown_now:find_attached_popup(other.id)
				if near and near.popup == e.popup then
					on = near
					if other.id == "tabs" then
						for _, node in ipairs(near.input:list_nodes_at(e.x / near.popup.scale, e.y / near.popup.scale)) do index = index or tonumber(node.path:match("tab (%d+)")) end
					end
				end
			end
			-- No pointer comes while something is dragged: this keeps the controls there.
			shown_now:set_pointer_over_content(on ~= nil and e.drag_phase ~= "leave" and e.drag_phase ~= "drop")
			if e.drag_phase == "leave" then return true end
			local as = on and drops and drops.takes(e.data_offer) or nil
			if e.drag_phase ~= "drop" then
				e.data_offer.set_accepted_type(as)
				return true
			end
			if as and drops then drops.take(e.data_offer, index) else e.data_offer.finish_reading() end
			return true
		end
		local helps = help_popups.new({ create_markdown_elements = o.create_markdown_elements, user_preferences = person, get_colors = function() return options.get_theme().panel end, get_pixels_per_unit = function() return win.scale end, open_popup = function(root, place, pointer) return open_near(root, place, pointer, function(all) return all.panel end) end })
		local size = ""
		-- What ends the offer of a field once everybody has had the key that was pressed; it does nothing if that has begun it.
		local offer_ends = nil --: is(offer_ends, Optional(Function({}, {})))
		-- The keys of held bindings that are down in this window.
		local holding = bindings.create_held_keys()
		-- A text is asked for before the popup with its field is there. What is pressed until then is for that field, and not for the window's bindings.
		-- Escape isn't held, so that a text can be given up even if the popup can't be opened.
		local key_presses_waiting_for_text_field = {} --: is(key_presses_waiting_for_text_field, List(windows.KeyPressEvent))
		local function key_event(e)
			--: is(e, windows.KeyPressEvent)
			--: returns(Boolean)
			local key = { key_name = e.key_name, text = e.text, is_shift_pressed = e.is_shift_pressed, is_ctrl_pressed = e.is_ctrl_pressed, is_alt_pressed = e.is_alt_pressed, is_super_pressed = e.is_super_pressed, is_repeat = e.is_repeat or false, time_ms = e.time_ms }
			--: is(key, controls.Key)
			local name = bindings.input_from_key_event(key)
			local event = { pointer_x = nil, pointer_y = nil, is_button_pressed = false, control_id = nil, text = key.text, held_keys = holding, key_name = key.key_name, is_repeat = key.is_repeat } --: is(event, bindings.CommandEvent)
			local over = panel
			if key.key_name == "escape" and (given.input:cancel_selection_frame_or_painting() or over ~= nil and over:cancel_selection_frame_or_painting()) then return true end
			if marks:is_open() then
				if name then bindings.run_bound_command(o.bindings, marks:create_commands(), "menu", name, false, event) end
				return true
			end
			local open_panel = panel
			if open_panel then
				if name and bindings.is_bound(o.bindings, "cancel", "thing", name) then
					open_chooser(nil)
					return true
				end
				if not key.is_ctrl_pressed and not key.is_alt_pressed and (key.key_name == "down" or key.key_name == "up") then
					key.key_name, key.is_shift_pressed = "tab", key.key_name == "up"
				end
				if not open_panel:handle_key(key) and name then options.press(name, true, event) end
				return true
			end
			local asked = control("typed")
			local near, ends = asked and shown_now:find_attached_popup("typed"), asked and asked.offer_ends
			if ends then
				if not bindings.is_modifier(key) then offer_ends = ends end
			elseif asked and not near and key.key_name ~= "escape" then
				key_presses_waiting_for_text_field[#key_presses_waiting_for_text_field + 1] = e
				return true
			elseif near then
				if not near:handle_key(key) and name then options.press(name, true, event) end
				return true
			end
			local typed_in = given.input:get_focused_text_field()
			if typed_in and typing.is_field_help_key(typed_in, key) then return false end
			if not typed_in and given.input:can_focused_element_handle_key(key) then return false end
			-- Typing hides the controls, so that they don't cover the text.
			if key.text and not key.is_ctrl_pressed and not bar_now() then shown_now:hide_until_pointer_moves() end
			local is_in_text, uses_key = given.input:does_text_field_take_key(key), options.view.uses_key
			if uses_key and not is_in_text and uses_key(key, not win.lacks_key_release_events) then return true end
			for _, press in ipairs(bindings.list_inputs_from_key_event(key)) do if options.press(press, is_in_text, event) then return true end end
			return false
		end
		-- Scrolling counts as one press per step where that's bound to something. Touchpads send many small steps, which are added up to this distance (logical pixels).
		local WHEEL_STEP, turned, turned_on, is_taken_here = 60, 0, "", true
		-- on: the part of the toolbar, or nil: over the content, where it scrolls if nothing handles the press.
		local function wheel_event(e, on)
			--: is(e, windows.PointerScrollEvent); is(on, Optional(String))
			--: returns(Boolean)
			local pressed = win:get_pressed_modifiers()
			local shift, ctrl, alt, super = pressed.is_shift_pressed, pressed.is_ctrl_pressed, pressed.is_alt_pressed, pressed.is_super_pressed
			local x, y, steps = e.x / win.scale, e.y / win.scale, e.steps_y
			if not on and ctrl and given.input:can_zoom_at(x, y) then
				turned = 0
				return false
			end
			local by = steps or e.delta_y / win.scale / WHEEL_STEP
			if turned_on ~= (on or "") or turned * by < 0 then turned, turned_on = 0, on or "" end
			turned = turned + by
			local name = bindings.input_from_key_event({ key_name = (on and on .. ":" or "") .. (turned < 0 and "wheel:up" or "wheel:down"), text = nil, is_shift_pressed = shift, is_ctrl_pressed = ctrl, is_alt_pressed = alt, is_super_pressed = super, is_repeat = false, time_ms = 0 })
			if not name or #(o.bindings.bindings_by_input["thing " .. name] or {}) == 0 then
				turned = 0
				return false
			end
			local event = { pointer_x = x, pointer_y = y, is_button_pressed = false, control_id = on } --: is(event, bindings.CommandEvent)
			while math.abs(turned) >= 1 do
				turned = turned - (turned < 0 and -1 or 1)
				is_taken_here = options.press(name, given.input:does_text_field_take_key(nil), event)
			end
			return is_taken_here or ctrl or alt or super
		end
		local scrolled = nil --: is(scrolled, Optional(windows.PointerScrollEvent))
		turn_wheel = function(part) if scrolled then wheel_event(scrolled, part) end end
		-- What the view was last told (way.View's keep_still). A drag takes the button's release with it, so leaving ends it too.
		local is_still = false
		local function tell_still()
			local now = buttons_down > 0 or marks:is_open()
			if now == is_still then return end
			is_still = now
			local keep = options.view.set_automatic_movement_paused
			if keep then keep(now) end
		end
		-- way.View's key_moved.
		local function tell_moved(kernel_number, is_down)
			--: is(kernel_number, Optional(Number)); is(is_down, Boolean)
			--: returns()
			local hear = options.view.key_moved
			if not hear or not kernel_number then return end
			-- One that is let go counts everywhere, or it would stay down.
			if not is_down or not (marks:is_open() or panel or shown_now:find_attached_popup("typed") or given.input:does_text_field_take_key(nil)) then hear(kernel_number, is_down) end
		end
		-- An event that one of the popups beside the window or over it may be for. Returns whether it was. A function of its own, as handle_event is at LuaJIT's limit of 60 upvalues.
		local function handle_popup_event(e)
			--: is(e, windows.WindowEvent)
			--: returns(Boolean)
			-- A click ends the hint of the button, which would cover what the click brings up.
			if e.discriminator == "pointer_button" and e.is_pressed and tip_of then
				tip_of, adjacent_control_interaction.dismissed_button_hint_text = nil, adjacent_control_interaction.hovered_button_hint_text
				noted:record_change("tip")
			else end
			if popups_of_this_window.window_path_popup and popups_of_this_window.window_path_popup.handle_window_path_popup_event(e) then return true end
			local near = marks.attached_popup
			if near and near:handle_event(e) then
				if near.is_closed then marks:close() end
				return true
			end
			if helps:handle_event(e) then return true end
			local open_panel = panel
			if open_panel and open_panel:handle_event(e) then
				if open_panel.is_closed then open_chooser(nil) end
				return true
			end
			return shown_now:handle_event(e)
		end
		return { list_faded_areas = function()
			local all, tag = o.states, win.tag
			return all and tag and all.of(tag).holes or {}
		end, handle_event = function(e)
			tell_states(e)
			if e.discriminator == "drag" and e.popup then return drag_beside(e) end
			if e.discriminator == "drag" then
				local drops = options.drop_beside
				if drops and drops.joins(e.data_offer) then shown_now:set_pointer_over_content(e.drag_phase ~= "leave" and e.drag_phase ~= "drop") end
			else end
			scrolled = e.discriminator == "scroll" and e or nil
			if e.discriminator == "pointer_button" and not e.popup then buttons_down = math.max(0, buttons_down + (e.is_pressed and 1 or -1)) elseif e.discriminator == "pointer_leave" then buttons_down = 0 else end
			tell_still()
			if e.discriminator == "pointer_button" or e.discriminator == "pointer_leave" or e.discriminator == "scroll" or e.discriminator == "key" or e.discriminator == "drag" then end_hover() else end
			if e.discriminator == "pointer_button" then
				local asked, near = e.is_pressed and control("typed") or nil, shown_now:find_attached_popup("typed")
				local ends = asked and asked.offer_ends
				if ends and near and near.popup == e.popup then options.press("typed:click", false, { pointer_x = nil, pointer_y = nil, is_button_pressed = true, control_id = nil }) elseif ends then ends() end
			else end
			if e.discriminator == "resize" and not e.popup then
				local now = ("%d %d"):format(e.device_width, e.device_height)
				if now ~= size then
					size = now
					marks:close()
					open_chooser(nil)
					if popups_of_this_window.window_path_popup then popups_of_this_window.window_path_popup.close_window_path_popup() end
					shown_now:notify_parent_window_size_changed()
					noted:record_change("fits")
				end
				return false
			elseif e.discriminator == "key" then
				if not e.is_repeat then tell_moved(e.kernel_number, true) end
				return key_event(e)
			elseif e.discriminator == "key_up" then
				tell_moved(e.kernel_number, false)
				bindings.release_keys(holding, e.key_name)
				return true
			elseif e.discriminator == "modifier_or_dead_key" then
				tell_moved(e.kernel_number, true)
				-- Only a held binding can have it, and only where a key would get to the bindings.
				if marks:is_open() or panel or shown_now:find_attached_popup("typed") then return true end
				options.press(e.key_name, given.input:does_text_field_take_key(nil), { pointer_x = nil, pointer_y = nil, is_button_pressed = false, control_id = nil, held_keys = holding, key_name = e.key_name, is_repeat = false })
				return true
			elseif e.discriminator == "scroll" and not e.popup and not marks:is_open() then return wheel_event(e, nil)
			elseif e.discriminator == "focus" then
				if e.is_window_focused then
					options.on_focused()
				else
					bindings.release_keys(holding, nil)
					local hear = options.view.key_moved
					if hear then hear(nil, false) end
					local asked = control("typed")
					if asked and asked.offer_ends then asked.offer_ends() end
					marks:close()
					open_chooser(nil)
					shown_now:set_pointer_over_content(false)
				end
				return false
			elseif e.discriminator == "window_move_response" then
				if e.is_moved_by_system then shown_now:cancel_press() else options.move_refused() end
				return true
			elseif e.discriminator == "pointer_move" and not e.popup then
				local x, y = e.x / win.scale, e.y / win.scale
				if marks:is_open() then
					marks:handle_pointer_move(x, y)
					return true
				end
				moved_at = o.now_ms()
				hover_at(x, y)
				shown_now:set_pointer_over_content(true)
				shown_now:notify_pointer_position_in_parent_window(x, y)
				adjacent_control_interaction.is_pointer_over_control_rows = false
				return false
			elseif e.discriminator == "window_origin_moved" then
				shown_now:notify_parent_window_origin_moved(e.window_origin_offset_x_px, e.window_origin_offset_y_px)
				return true
			elseif e.discriminator == "pointer_leave" and not e.popup then
				shown_now:set_pointer_over_content(false)
				return false
			elseif e.discriminator == "pointer_button" and not e.popup then
				local x, y, event = e.x / win.scale, e.y / win.scale, nil
				--: is(event, Optional(bindings.CommandEvent))
				if marks:is_open() then
					if e.is_pressed then marks:handle_press(x, y) else marks:handle_release(x, y) end
					return true
				end
				if not e.is_pressed then return false end
				if panel then
					open_chooser(nil)
					return true
				end
				if e.button == 1 and options.handle_pick_click(given.list_element_paths_at(x, y)) then return true end
				event = { pointer_x = x, pointer_y = y, is_button_pressed = true, control_id = nil }
				local other = e.button == 4 and "button:back" or e.button == 5 and "button:forward" or e.button == 2 and "item:middle"
				if other then return options.press(other, false, event) end
				return e.button == 3 and options.press("right:down", false, event)
			end
			return handle_popup_event(e)
		end, on_unhandled_event = function(e)
			if e.discriminator ~= "key" then return end
			local key = { key_name = e.key_name, text = e.text, is_shift_pressed = e.is_shift_pressed, is_ctrl_pressed = e.is_ctrl_pressed, is_alt_pressed = e.is_alt_pressed, is_super_pressed = e.is_super_pressed, is_repeat = e.is_repeat or false, time_ms = e.time_ms } --: is(key, controls.Key)
			for _, press in ipairs(bindings.list_inputs_from_key_event(key)) do
				if options.press(press, given.input:does_text_field_take_key(key), { pointer_x = nil, pointer_y = nil, is_button_pressed = false, control_id = nil, text = e.text, is_fallback_pass = true }) then return end
			end
		end, draw_if_changed = function()
			local all, tag = o.states, win.tag
			if all and tag then all.join(tag, member) end
			tell_still()
			local ends = offer_ends
			if ends then
				offer_ends = nil
				ends()
			end
			marks:show_if_due()
			local near = marks.attached_popup
			if near then near:draw_if_changed() end
			if rests_in() == 0 then
				shown_now:hide_until_pointer_moves()
				rests_idle = true
			elseif rests_idle and shown_now.is_hidden_until_pointer_moves then
				-- For example, playing has stopped.
				local _, bar = bar_now()
				if not bar or not bar.is_idle_hidden() then shown_now:set_pointer_over_content(shown_now.is_pointer_over_content) end
				rests_idle = shown_now.is_hidden_until_pointer_moves
			end
			shown_now:show_popups()
			if #key_presses_waiting_for_text_field > 0 then
				local near = shown_now:find_attached_popup("typed")
				if near then
					local waiting = key_presses_waiting_for_text_field
					key_presses_waiting_for_text_field = {}
					for _, press in ipairs(waiting) do key_event(press) end
				elseif not control("typed") then key_presses_waiting_for_text_field = {} end
			end
			if popups_of_this_window.window_path_popup then popups_of_this_window.window_path_popup.draw_window_path_popup_if_changed() end
			show_tip()
			show_hover()
			show_panel()
			local field, x, y = given.input:get_focused_text_field()
			helps:update_popup(field, x, y, win.device_width / win.scale, win.device_height / win.scale)
			take_pointer()
		end, list_backdrop_areas = function()
			local out = {} --: is(out, List(behinds.BackdropArea))
			shown_now:add_backdrop_areas(out)
			if popups_of_this_window.window_path_popup then popups_of_this_window.window_path_popup.add_window_path_popup_backdrop_areas(out) end
			if tip then tip:add_backdrop_areas(out) end
			if hover then hover:add_backdrop_areas(out) end
			if panel then panel:add_backdrop_areas(out) end
			helps:add_backdrop_areas(out)
			local near = marks.attached_popup
			if near then near:add_backdrop_areas(out) end
			return out
		end, is_drawn = function()
			local near = marks.attached_popup
			return (not near or near:is_drawn()) and (not panel or panel:is_drawn()) and (not tip or tip:is_drawn()) and (not popups_of_this_window.window_path_popup or popups_of_this_window.window_path_popup.is_window_path_popup_drawn()) and (not hover or hover:is_drawn()) and helps:is_drawn() and shown_now:is_drawn()
		end, get_ms_until_next_event = function()
			local least = nil --: is(least, Optional(Number))
			for _, one in ipairs({ hover_ms and math.max(0, hover_ms - o.now_ms()) or math.huge, hover and hover:get_ms_until_next_event() or math.huge, popups_of_this_window.window_path_popup and popups_of_this_window.window_path_popup.get_ms_until_window_path_popup_event() or math.huge, marks:get_ms_until_shown() or math.huge, shown_now:get_ms_until_next_event() or math.huge, marks.attached_popup and marks.attached_popup:get_ms_until_next_event() or math.huge, panel and panel:get_ms_until_next_event() or math.huge, tip and tip:get_ms_until_next_event() or math.huge, tip_of and not tip and math.max(0, tip_ms - o.now_ms()) or math.huge, helps:get_ms_until_next_event() or math.huge, rests_in() or math.huge, wants_taken ~= taken and math.max(0, wanted_since + SETTLED_MS - o.now_ms()) or math.huge }) do
				if one < (least or math.huge) then least = one end
			end
			return least
		end, close = function()
			marks:close()
			if popups_of_this_window.window_path_popup then popups_of_this_window.window_path_popup.close_window_path_popup() end
			if panel then panel:close() end
			if tip then tip:close() end
			end_hover()
			helps:close()
			shown_now:close()
		end, hide = function()
			local all, tag = o.states, win.tag
			if all and tag then all.leave(tag, member) end
			marks:close()
			open_chooser(nil)
			if popups_of_this_window.window_path_popup then popups_of_this_window.window_path_popup.close_window_path_popup() end
			if tip then tip:close() end
			tip = nil
			end_hover()
			helps:close()
			shown_now:close()
			-- Another content decides what the window takes of the pointer meanwhile.
			taken, wants_taken, places = "\0", "", nil
		end, get_focused_text_field = function()
			local near = panel or control("typed") and shown_now:find_attached_popup("typed")
			if not near then return nil, 0, 0, nil end
			local field, x, y = near:get_focused_text_field()
			return field, x, y, near.popup
		end }
	end

	-- The window -----------------------------------------------------------------------------------------------------

	local remembered = options.saved_presentation_state
	local id, place = remembered.session, placed.placement_from_json(remembered.place)
	-- What is dropped on it and opens in a window of its own is opened where it was dropped, if the desktop says where this one is.
	local own = options.passing
	local passing = { on_drag_moved = own.on_drag_moved, find_draggable_content = own.find_draggable_content, create_clipboard_data_source = own.copied, find_accepted_media_type = own.find_accepted_media_type, on_drag_over_changed = own.on_drag_over_changed, on_drop_or_paste = function(given, x, y)
		local now = placed.placement_from_json(remembered.place)
		own.on_drop_or_paste(given, now and x and y and { monitor_connector_name = now.monitor_connector_name, x = now.x + x, y = now.y + y } or nil)
	end } --: is(passing, ui_windows.DataTransferCallbacks)
	local content = shown.new({ user_preferences = options.person or person, ui_state = options.ui_state, get_page = options.page, find_large_image = view.find_large_image, find_picture = view.pictures, get_document_view = view.documents, create_formatted_text_view = o.formatted_text_view_constructor })
	local wanted = { title = options.title, user_preferences = person, ui_state = options.ui_state, is_undecorated = true, prefers_floating = true, compute_size = view.size, initial_size = options.initial_size, session = { desktop_session_id = type(id) == "string" and id or nil, on_session_id_received = function(new)
			options.remember("session", new)
		end, saved_placement = place, initial_position = options.spot, on_placement_changed = function(now) options.remember("place", placed.json_from_placement(now)) end, on_placement_restored = function(workspace) if workspace then options.restored(workspace) end end }, get_aspect_ratio = view.shape and function()
			local win = inside and inside.window
			if win then
				local pressed = win:get_pressed_modifiers()
				for name, is_held in pairs({ shift = pressed.is_shift_pressed, ctrl = pressed.is_ctrl_pressed, alt = pressed.is_alt_pressed, super = pressed.is_super_pressed }) do
					if is_held and bindings.is_bound(o.bindings, "any shape", "resize", name) then return nil end
				end
			end
			return view.shape and view.shape()
		end or nil, min_width = 24, min_height = 24, create_extension = with,
		wrap_in_border = window_borders.create_border_wrapper(function()
			local seen = options.get_theme()
			return view.is_paper and seen.line or nil, view.is_shaped and view.is_shaped() and 0 or seen.corner_radii_px.window
		end), get_blur_corner_radius_px = function(state)
			o.blurs(state.can_blur)
			local seen, win = options.get_theme(), inside and inside.window
			if win then win:set_borderless(view.is_shaped ~= nil and view.is_shaped()) end
			if not view.is_paper or seen.window >= 1 or not effects.asks_blur(seen.backdrop.window) then return nil end
			return state.draws_own_corners and seen.corner_radii_px.window or 0
		end, wrap_in_frame = function(root) return root end, on_focus_lost = options.on_user_interaction, on_events_handled = options.on_user_interaction, log = o.log,
		create_root_element = options.around and options.around.root(content) or content,
		data_transfer_callbacks = passing, on_closed = function(lost)
			local all, tag = o.states, inside and inside.window.tag
			if all and tag then all.leave(tag, member) end
			options.on_closed(lost ~= nil)
			-- What it has read, such as the settings, outlives the window and would keep it.
			is_closed, controls_kept = true, nil
			changes.stop_tracking_reads(controls_reader)
		end } --: is(wanted, ui_windows.UiWindowOptions)
	local window, why = nil, nil --: is(window, Optional(ui_windows.WindowContentHandle)); is(why, Optional(String))
	if over and is_added then window, why = over.add_content(wanted) elseif over then window, why = over.replace(wanted) else window, why = o.windows:open_window(wanted) end
	if not window then return nil, why end
	opened = window
	local under = window
	local tools = {} --: is(tools, List(presentations.Tool))
	for i, tool in ipairs(o.tools) do tools[i] = { id = tool.id, run = function(at) if inside then tool.run(inside, at) end end } end
	return { state = function()
		local all, tag = o.states, inside and inside.window.tag
		return all and tag and all.of(tag) or window_states.NONE
	end, replace = function(new)
		local adjacent_controls = popups_of_this_window.adjacent_controls
		local released_adjacent_control_popups = adjacent_controls and adjacent_controls:release_popups_for_replacement_window_content() or nil
		local replacement, why_not = open_window(o, new, under, false, { popups_released_for_replacement_content = released_adjacent_control_popups, is_pointer_over_control_rows = adjacent_control_interaction.is_pointer_over_control_rows, control_rows_width_limit_px = adjacent_control_interaction.control_rows_width_limit_px, dismissed_button_hint_text = adjacent_control_interaction.dismissed_button_hint_text })
		if not replacement and released_adjacent_control_popups then besides.close_released_adjacent_control_popups(released_adjacent_control_popups) end
		return replacement, why_not
	end, open_tab = function(new) return open_window(o, new, under, true, nil) end, come = window.show_content, is_active_tab = window.is_content_shown, close = window.close, forget = window.discard_saved_position, switch_to_window = window.switch_to_window, request_activation = window.request_activation, set_title = window.set_title, size = window.get_size, move_and_resize = window.move_and_resize, copy = window.set_clipboard, read_clipboard = window.read_clipboard,
		clipboard = function() return inside and inside.window:get_data_offer("clipboard") end, list_element_paths_at = function(x, y) return inside and inside.list_element_paths_at(x, y) or {} end, box = function(is_it) return inside and inside.find_element_box(is_it) end,
		open_menu = function(x, y, is_held, items, _, chosen)
			local adjacent_controls = popups_of_this_window.adjacent_controls
			if adjacent_controls then adjacent_controls:hide() end
			local marking_menu = popups_of_this_window.marking_menu
			if marking_menu then marking_menu:open(x, y, is_held, items, chosen) end
		end, open_chooser = function(id)
			local new = open_id ~= id and id or nil
			open_chooser(new)
		end, pan = function(is_on)
			-- Without the release, what the key does otherwise would never come.
			if not inside or is_on and inside.window.lacks_key_release_events then return false end
			return inside.input:set_panning(is_on)
		end, hide_controls = function()
			local now = popups_of_this_window.adjacent_controls
			if not now or not now.are_controls_visible then return false end
			now:hide()
			return true
		end, move = function()
			local win = inside and inside.window
			stays_here = win ~= nil and not win:begin_move()
			local all = o.states
			if all and win then
				is_carried = true
				all.move()
			end
			return win ~= nil
		end, maximize = function() if inside then inside.window:toggle_maximized() end end, drag = function(offered, on)
			local near = on == "window_path_popup" and popups_of_this_window.window_path_popup and popups_of_this_window.window_path_popup.find_open_window_path_popup() or on and popups_of_this_window.adjacent_controls and popups_of_this_window.adjacent_controls:find_attached_popup(on)
			return inside ~= nil and inside.start_drag(offered, near and near.popup or nil)
		end, presentation_actions = tools }, nil
end

return function(o)
	--: is(o, Options)
	local made = { nest_in = function(nest_options) return nested_parts(o.formatted_text_view_constructor, nest_options) end, preview_beside = function(preview_options) return side_preview(o.formatted_text_view_constructor, preview_options) end, REMEMBERED = { "session", "place", "preview_grew" }, open_palette = desktop_palette({ windows = o.windows, person = o.person, bindings = o.bindings, blurs = o.blurs, log = o.log }), open = function(options) return open_window(o, options, nil, false, nil) end } --: is(made, presentations.Presentation)
	return made
end
