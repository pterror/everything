-- The window of the command palette on the desktop.
--
--   desktop_palette({ windows, person, bindings, blurs, log }) -> pdog.presentation's open_palette
local bindings = require("ui.input_bindings")
local controls = require("ui.control")
local window_borders = require("ui.window_border")
local effects = require("backdrop.effects")
local elements = require("ui.elements")
local presentations = require("pdog.presentation")
local selections = require("window.data_exchange")
local shown = require("ui.window_renderer")
local ui_windows = require("ui.window")

--: Options = { windows = ui_windows.Windows, person = elements.UserPreferences, bindings = bindings.BindingIndex, blurs = Function({ Boolean }, {}), log = Function({ String }, {}) }
--: is_data_type(Options)

local WIDE, HIGH = 620, 440

--: extends(ui_windows.WindowContentHandle, presentations.PaletteWindow)

local function desktop_palette(tools)
	--: is(tools, Options)
	--: returns(Function({ presentations.PaletteOptions }, { Optional(presentations.PaletteWindow), Optional(String) }))
	return function(o)
		--: is(o, presentations.PaletteOptions)
		local commands = o.commands
		return tools.windows:open_window({ title = o.title, user_preferences = tools.person, ui_state = o.ui_state, receives_keys_before_focus = true, is_undecorated = true, prefers_floating = true, closes_on_press_outside_window = true, compute_size = function() return WIDE, HIGH end, min_width = 240, min_height = 160,
			wrap_in_border = window_borders.create_border_wrapper(function()
				local seen = o.get_theme()
				return seen.line, seen.corner_radii_px.window
			end), get_blur_corner_radius_px = function(state)
				tools.blurs(state.can_blur)
				if not effects.asks_blur(o.get_theme().backdrop.finder) then return nil end
				return state.draws_own_corners and o.get_theme().corner_radii_px.window or 0
			end, wrap_in_frame = function(root) return root end, on_focus_lost = function() end, log = tools.log, create_root_element = shown.new({ user_preferences = tools.person, ui_state = o.ui_state, get_page = o.page, find_picture = o.pictures }),
			data_transfer_callbacks = { find_draggable_content = function() return nil, nil end, create_clipboard_data_source = function() return nil end, find_accepted_media_type = function(given) return o.takes(given) end, on_drag_over_changed = function() end, on_drop_or_paste = o.take },
			create_extension = function(inside)
				commands["put beside"] = { run = function()
					local given = inside.window:get_data_offer("clipboard")
					if not given or selections.find_text_type(given.media_types) or not o.takes(given) then return false end
					o.take(given)
					return true
				end }
				return { handle_event = function(e)
					if e.discriminator ~= "key" then return false end
					local key = { key_name = e.key_name, text = e.text, is_shift_pressed = e.is_shift_pressed, is_ctrl_pressed = e.is_ctrl_pressed, is_alt_pressed = e.is_alt_pressed, is_super_pressed = e.is_super_pressed, is_repeat = e.is_repeat or false, time_ms = e.time_ms } --: is(key, controls.Key)
					if o.hear and o.hear(key) then return true end
					local name = bindings.input_from_key_event(key)
					return name ~= nil and bindings.run_bound_command(tools.bindings, commands, "palette", name, true, { pointer_x = nil, pointer_y = nil, is_button_pressed = false, control_id = nil })
				end, on_unhandled_event = function() end, draw_if_changed = function() end, is_drawn = function() return true end, get_ms_until_next_event = function() return nil end, close = function() end, get_focused_text_field = function() return nil, 0, 0, nil end }
			end, on_closed = o.on_closed })
	end
end

return desktop_palette
