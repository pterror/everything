-- A UI in a window (ui.window), on the tests' own compositor, which draws no title bar.
local handed = require("pdog_tests.handed")
local arrange = require("ui.layout_functions")
local behaviors = require("ui.behaviors")
local elements = require("ui.elements")
local images = require("text.glyphs")
local keeping = require("ui.persistent_state")
local keyboards = require("input.keyboard")
local layouts = require("text.layout")
local persons = require("ui.user_preferences")
local memory = require("bind.memory")
local pixel_images = require("draw.pixel_image")
local plane_page = require("pdog_tests.page.plane")
local planes = require("ui.zoomable_plane")
local shown = require("ui.window_renderer")
local shows = require("ui.window")
local trials = require("ui.test_window")
local windows = require("window.window")
local wire = require("wayland.wire_format")

local support = ... or error("lua/pdog_tests/run.lua runs this", 0)
--: is(support, handed.Support)

local u32 = wire.u32

local function box(list, w, h) list:fill(0, 0, w, h, 0xff336699) end
--: is(box, elements.DrawFunction)

local T = {}

local function plain(list, w, h) list:fill(0, 0, w, h, 0xffdddddd) end
--: is(plain, elements.DrawFunction)

-- 34 px high, with a button at its end.
local down, across = arrange.create_column_layout(0, { 0, 1 }), arrange.create_row_layout(0, { 1 })
local function frame(program, close)
	--: is(program, elements.Element); is(close, Function({}, {}))
	--: returns(elements.Element)
	return { discriminator = "group", layout_manager = down, children = {
		{ discriminator = "group", layout_manager = across, control = { role = "title bar" }, children = {
			{ discriminator = "drawing", draw = plain, draw_arguments = {}, width = 0, height = 34 },
			{ discriminator = "drawing", key = "close", draw = box, draw_arguments = {}, width = 34, height = 34,
				control = behaviors.create_button_control({ name = "Close", press = close, should_preserve_focus = true }) },
		} },
		program,
	} }
end

function T.a_title_bar_where_the_compositor_draws_none()
	--: returns()
	local comp = support.compositor.new({ globals = { wl_seat = 8 } })
	local pressed, paused = 0, 0
	local button = { discriminator = "drawing", key = "b", draw = box, draw_arguments = {}, width = 0, height = 0,
		control = behaviors.create_button_control({ name = "Go", press = function() pressed = pressed + 1 end }) }
	--: is(button, elements.Element)
	local function point(x, y)
		--: is(x, Number)
		--: is(y, Number)
		--: returns()
		comp:event(comp:id("wl_pointer"), 2, u32(0) .. u32(x * 256) .. u32(y * 256))
		comp:event(comp:id("wl_pointer"), 5, "")
	end
	local function press(x, y)
		--: is(x, Number)
		--: is(y, Number)
		--: returns()
		point(x, y)
		for down = 1, 0, -1 do
			comp:event(comp:id("wl_pointer"), 3, u32(42) .. u32(0) .. u32(0x110) .. u32(down))
			comp:event(comp:id("wl_pointer"), 5, "")
		end
	end
	local steps = {
		function() comp:event(comp:id("wl_seat"), 0, u32(1)) end,
		function() comp:event(comp:id("wl_pointer"), 0, u32(7) .. u32(comp.surface) .. u32(0) .. u32(0)) end,
		function() press(100, 100) end,
		function()
			assert(pressed == 1, "the program's button")
			press(40, 15)
		end,
		function()
			assert(comp:find("xdg_toplevel", 5), "moved by its title bar")
			press(299, 199)
		end,
		function()
			assert(comp:find("xdg_toplevel", 6), "resized by its corner")
			press(275, 15)
		end,
	}
	--: is(steps, List(Function({}, {})))
	local at = 0
	comp.waiting = function()
		--: returns(Boolean)
		comp:frame()
		comp:release()
		at = at + 1
		local step = steps[at] or error("the window is still open", 0)
		step()
		return true
	end
	local system = { now_ms = function() return comp.now end,
		open_window = function() return comp:open({ width = 300, height = 200 }), nil end, garbage_collection_scheduler = support.never_collecting_garbage_collection_scheduler }
	--: is(system, shows.WindowSystem)
	local shown, closed = shows.new(system), 0
	local ok = shown:open_window({ title = "Test", user_preferences = persons.new(support.style(16).fonts, 1, false), ui_state = keeping.new(nil),
		create_root_element = function() return button end, wrap_in_frame = frame, on_focus_lost = function() paused = paused + 1 end,
		on_closed = function() closed = closed + 1 end, log = function(message) error(message, 0) end })
	shown:run()
	assert(ok and pressed == 1 and paused == 0 and closed == 1 and at == #steps)
end

local KEYMAP = [=[
xkb_keymap {
	xkb_keycodes { <SHIFT> = 50; <CTRL> = 37; };
	xkb_types { type "ONE_LEVEL" { modifiers = none; level_name[1] = "Any"; }; };
	xkb_compat { };
	xkb_symbols {
		key <SHIFT> { type = "ONE_LEVEL", [ Shift_L ] };
		key <CTRL> { type = "ONE_LEVEL", [ Control_L ] };
		modifier_map Shift { <SHIFT> };
		modifier_map Control { <CTRL> };
	};
};
]=]

function T.a_wheel_with_ctrl_and_shift()
	--: returns()
	local comp = support.compositor.new({ globals = { wl_seat = 8 } })
	local kept, picture = keeping.new(nil), { pixels = support.memory.UInt32s(1), width = 1, height = 1 }
	--: is(picture, pixel_images.PixelImage)
	local plane = kept:get_plane_view("map")
	local model = { area = function() return "" end, give = function() end, list = plane_page.list(kept), plane = plane, turned = function() return 0 end, turn = function() end, w = 1200, h = 1800 }
	--: is(model, plane_page.Model)
	local function wheel(axis, steps)
		--: is(axis, Number)
		--: is(steps, Number)
		--: returns()
		comp:event(comp:id("wl_pointer"), 9, u32(axis) .. u32(steps * 120))
		comp:event(comp:id("wl_pointer"), 4, u32(0) .. u32(axis) .. u32(steps * 15 * 256))
		comp:event(comp:id("wl_pointer"), 5, "")
	end
	local function hold(mask)
		--: is(mask, Number)
		--: returns()
		comp:event(comp:id("wl_keyboard"), 4, u32(5) .. u32(mask) .. u32(0) .. u32(0) .. u32(0))
	end
	local before, place = 0, kept:get_scroll_position("/map/all")
	local function x()
		--: returns(Number)
		return place:get_scroll_anchor().horizontal_offset_px or 0
	end
	local function y()
		--: returns(Number)
		return place:get_scroll_anchor().item_offset_px
	end
	local was_x, was_y = 0, 0
	local steps = {
		function() comp:event(comp:id("wl_seat"), 0, u32(3)) end,
		function()
			comp:event(comp:id("wl_keyboard"), 0, u32(1) .. u32(#KEYMAP + 1), { KEYMAP .. "\0" })
			comp:event(comp:id("wl_keyboard"), 1, u32(3) .. u32(comp.surface) .. u32(0))
			comp:event(comp:id("wl_pointer"), 0, u32(7) .. u32(comp.surface) .. u32(150 * 256) .. u32(750 * 256))
			comp:event(comp:id("wl_pointer"), 5, "")
		end,
		function()
			before = plane:get_scale()
			hold(4)
			for _ = 1, 6 do wheel(0, -1) end
		end,
		function()
			assert(plane:get_scale() > 2 * before, "ctrl makes it larger")
			was_x, was_y = x(), y()
			hold(1)
			wheel(0, 1)
		end,
		function()
			assert(x() < was_x and y() == was_y, "shift goes to the side")
			was_x = x()
			hold(0)
			wheel(0, 1)
		end,
		function()
			assert(x() == was_x and y() < was_y, "down")
			wheel(1, -1)
		end,
		function()
			assert(x() > was_x, "a wheel for that")
			comp:event(comp:id("xdg_toplevel"), 1, "")
		end,
	}
	--: is(steps, List(Function({}, {})))
	local at = 0
	comp.waiting = function()
		--: returns(Boolean)
		-- As long as something is still to be drawn.
		comp.now = comp.now + 1000
		comp:frame()
		comp:release()
		at = at + 1
		local step = steps[at] or error("the window is still open", 0)
		step()
		return true
	end
	local person = persons.new(support.style(16).fonts, 1, false)
	local system = { now_ms = function() return comp.now end, open_window = function()
		return comp:open({ width = 300, height = 800, read_keymap = function(text) return keyboards.keyboard_from_keymap_text(text, function() return nil end) end }), nil
	end, garbage_collection_scheduler = support.never_collecting_garbage_collection_scheduler }
	--: is(system, shows.WindowSystem)
	local all = shows.new(system)
	all:open_window({ title = "Test", user_preferences = person, ui_state = kept, wrap_in_frame = frame, on_focus_lost = function() end, on_closed = function() end, log = function(message) error(message, 0) end,
		create_root_element = shown.new({ user_preferences = person, ui_state = kept, get_page = function() return plane_page.page(model) end, find_picture = function() return picture end }) })
	all:run()
	assert(at == #steps)
end

-- In a window somebody has the focus from the start: who asks for it, else who had it the last time, else the first of what the page is about.
function T.who_has_the_focus_when_a_window_opens()
	--: returns()
	local function focus(prepare, opens)
		--: is(prepare, Function({ keeping.UiState, planes.PlaneView }, {}))
		--: is(opens, Boolean)
		--: returns(String)
		local kept = keeping.new(nil)
		local plane, list, clock = kept:get_plane_view("map"), plane_page.list(kept), { now_ms = 0 }
		--: is(clock, trials.TestClock)
		local model = { area = function() return "" end, give = function() end, list = list, plane = plane, turned = function() return 0 end, turn = function() end, w = 1200, h = 1800 }
		--: is(model, plane_page.Model)
		prepare(kept, plane)
		local picture = { pixels = support.memory.UInt32s(1), width = 1, height = 1 }
		--: is(picture, pixel_images.PixelImage)
		local person = persons.new(support.style(16).fonts, 1, false)
		local t = trials.new({ user_preferences = person, glyphs = support.glyphs(), memory = support.memory, blend_premultiplied_pixels_source_over = support.blend_premultiplied_pixels_source_over, ui_state = kept, width = 700, height = 700, clock = clock, should_focus_first_element = opens,
			create_root_element = shown.new({ user_preferences = person, ui_state = kept, get_page = function() return plane_page.page(model) end, find_picture = function() return picture end }) })
		return t.ui.tree_state.focused_path or "nobody"
	end
	local function nothing()
		--: returns()
	end
	assert(focus(nothing, true) == "/map/all", focus(nothing, true))
	assert(focus(nothing, false) == "nobody", "a browser gives it to nobody")
	local function before(kept)
		--: is(kept, keeping.UiState)
		--: returns()
		kept:set_focus("/actions/whole", false)
	end
	assert(focus(before, true) == "/actions/whole", "as it was")
	local function asks(kept, plane)
		--: is(kept, keeping.UiState)
		--: is(plane, planes.PlaneView)
		--: returns()
		before(kept)
		plane:request_focus()
	end
	assert(focus(asks, true) == "/map/all", "who asks")
end

function T.a_window_that_comes_after_all_were_closed_does_not_open()
	--: returns()
	local comp, opened = support.compositor.new({ globals = { wl_seat = 8 } }), 0
	local system = { now_ms = function() return comp.now end, open_window = function()
		opened = opened + 1
		return comp:open({ width = 300, height = 200 }), nil
	end, garbage_collection_scheduler = support.never_collecting_garbage_collection_scheduler } --: is(system, shows.WindowSystem)
	local shown = shows.new(system)
	shown:close_all()
	local ok, why = shown:open_window({ title = "Late", user_preferences = persons.new(support.style(16).fonts, 1, false), ui_state = keeping.new(nil),
		create_root_element = function() return { discriminator = "drawing", draw = box, draw_arguments = {}, width = 0, height = 0 } end, wrap_in_frame = frame, on_focus_lost = function() end, on_closed = function() end, log = function(message) error(message, 0) end })
	assert(not ok and why == "the app is ending" and opened == 0 and not shown:has_open_windows())
end

return T
