-- Proposed edits in a list, with a preview (ui.edit_review), used as a person would.
local handed = require("pdog_tests.handed")
local edit_set = require("text.edit_set")
local elements = require("ui.elements")
local reviews = require("ui.edit_review")
local keeping = require("ui.persistent_state")
local looks = require("ui.style_sheets")
local shown = require("ui.window_renderer")
local trials = require("ui.test_window")
local support = ... or error("lua/pdog_tests/run.lua runs this", 0)
--: is(support, handed.Support)
local eq = support.eq
local style = support.style(16)
local T = {}

local function part(text, from, to, replacement)
	--: is(text, Number); is(from, Number); is(to, Number); is(replacement, String)
	--: returns(edit_set.EditPart)
	return { text = text, from_byte = from, to_byte = to, replacement = replacement }
end

local function start(set)
	local kept, clock = keeping.new(nil), { now_ms = 0 } --: is(clock, trials.TestClock)
	local own = reviews.new({ edit_set = set, now_ms = function() return clock.now_ms end, ui_state = kept, get_text_name = function(address) return address end, create_highlighting_session = function() return nil end, get_code_options = function() return nil end })
	local person = { is_right_to_left = false, get_text_style = function() return style end } --: is(person, elements.UserPreferences)
	local sheet = looks.create_style_sheet({ page = { background_color = looks.create_color("paper", 0xffffffff), text_color = looks.create_color("ink", 0xff000000) } })
	local t = trials.new({ user_preferences = person, glyphs = support.glyphs(), memory = support.memory, pixel_row_blender = support.pixel_row_blender, ui_state = kept, clock = clock, width = 1200, height = 600,
		create_root_element = shown.new({ user_preferences = person, ui_state = kept, get_page = function() return { title = "Rename", style_sheet = sheet, header_elements = { { discriminator = "text", key = "status", text = own:get_status_text() } }, main_element = own:create_preview_element(), sidebar = own:create_side_panel() } end }) })
	return t, own
end

function T.choosing_what_is_applied()
	local a, b = "one two\nthree\none\n", "\tone\n"
	local set = { title = "Rename", texts = { { address = "a.txt", content = a }, { address = "b.txt", content = b }, { address = "c.txt", content = "" } }, entries = {
		{ edit_parts = { part(1, 0, 3, "ONE") } }, { edit_parts = { part(1, 14, 17, "ONE") } }, { label = "In b", edit_parts = { part(2, 1, 4, "ONE") } } } }
	--: is(set, edit_set.EditSet)
	local t, own = start(set)
	local function text_shown() return assert(own.preview_field):get_text() end
	eq(own:get_status_text(), "3 changes in 2 files") eq(#own.row_keys, 5)
	eq(own:get_row_label("entry 1 1"), "ONE two") eq(own:get_row_label("entry 3 2"), "In b")
	eq(text_shown(), "ONE two\nthree\nONE\n") eq(#assert(assert(own.preview_field).comparison).regions, 2)
	t:press_element("checkbox", "ONE two")
	eq(text_shown(), "one two\nthree\nONE\n") eq(own:get_status_text(), "2 of 3 changes in 2 files") eq(own:get_checked_state("text 1"), "mixed")
	t:press_element("checkbox", "a.txt") eq(own:get_checked_state("text 1"), "true")
	t:press_element("checkbox", "a.txt") eq(own:get_status_text(), "1 of 3 changes in 1 file")
	-- Selecting a row shows its text there, and doesn't change what is chosen.
	own:select_row("entry 3 2") t:process_pending_changes() eq(text_shown(), "\tONE\n") eq(assert(own.preview_field).edited_text.caret, 1) eq(own:get_checked_state("entry 3 2"), "true")
	assert(own.list):request_focus() t:process_pending_changes()
	t:press_key("space") eq(own:get_status_text(), "No changes selected") eq(text_shown(), b)
	t:press_key("space") t:press_key("up") t:press_key("up") eq(text_shown(), a)
	eq(assert((edit_set.compute_resulting_contents(own.edit_set, own:get_selected_entries())))[2], "\tONE\n")
	-- Closing the row of a text hides its entries, and leaves them as they are.
	own:toggle_text_row("text 1") t:process_pending_changes() eq(#own.row_keys, 3) eq(t:find_node("checkbox", "ONE two") == nil, true)
	local now, left_out = edit_set.rebase(set, { "zero\n" .. a, "\tother\n", "" })
	own:replace_edit_set(now, left_out) t:process_pending_changes()
	eq(own:get_status_text(), "No changes selected") eq(#own.edit_set.entries, 2)
	own:set_entries_selected({ 1, 2 }, true) eq(text_shown(), "zero\nONE two\nthree\nONE\n") t:process_pending_changes()
	own:close()
end

return T
