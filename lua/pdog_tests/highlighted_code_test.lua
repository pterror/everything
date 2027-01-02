-- Tests pdog.highlighted_code with ui.page and ui.window_renderer. The highlighter answers when the test tells it to.
local formatted_text_nodes = require("pdog.startup.formatted_text_nodes")
local formatted_text_views = require("pdog.startup.formatted_text_views")
local highlighted_code = require("pdog.highlighted_code")
local html_pages = require("ui.page")
local persistent_state = require("ui.persistent_state")
local style_sheet_css = require("ui.style_sheet_css")
local style_sheets = require("ui.style_sheets")
local test_windows = require("ui.test_window")
local user_preferences = require("ui.user_preferences")
local window_renderer = require("ui.window_renderer")
local support = ...
local eq = support.eq

local T = {}

local CODE_TEXT = "local a = 1"
local function create_page_with_code(language, keyword_rule)
	return { title = "Code", style_sheet = style_sheets.create_style_sheet({ page = { background_color = style_sheets.create_color("paper", 0xffffffff), text_color = style_sheets.create_color("ink", 0xff20242b) }, syntax_keyword = keyword_rule }), header_elements = {},
		main_element = { discriminator = "formatted_text", key = "text", content_blocks = { { discriminator = "code", language = language, text = CODE_TEXT, marks = {} } } } }
end
local RED_KEYWORD_RULE = { text_color = style_sheets.create_color("red", 0xffff0000) }

-- Returns the highlighted code, the requests that the highlighter got, and a function that runs what is scheduled.
local function create_highlighted_code_with_manual_highlighter()
	local scheduled_callbacks, highlighter_requests = {}, {}
	local event_loop = { now_ms = function() return 0 end, schedule = function(callback) scheduled_callbacks[#scheduled_callbacks + 1] = callback end }
	local code = highlighted_code.create_highlighted_code({ read = function(text_analysis_request, on_result)
		highlighter_requests[#highlighter_requests + 1] = { text_analysis_request = text_analysis_request, on_result = on_result }
		return { cancel = function() end }
	end }, event_loop)
	local function run_scheduled_callbacks() while scheduled_callbacks[1] do table.remove(scheduled_callbacks, 1)() end end
	return code, highlighter_requests, run_scheduled_callbacks
end
local KEYWORD_RESULT = { discriminator = "done", value = { names = { "keyword.function", "variable" }, token_ranges = { 0, 5, 1, 6, 7, 2 } } }

local function create_html(code, language)
	local outcome = {}
	code.create_html_with_highlighting(function()
		return html_pages.create_html(create_page_with_code(language), { language = "en", is_right_to_left = false, max_table_rows = 1, style_sheet_urls = {}, create_formatted_text_nodes = formatted_text_nodes.create_formatted_text_converter(code.get_arrived_highlighted_ranges) })
	end, function(html, code_blocks_without_highlighting) outcome.html, outcome.code_blocks_without_highlighting = html, code_blocks_without_highlighting end)
	return outcome
end

function T.an_html_file_waits_for_the_highlighting()
	local code, highlighter_requests, run_scheduled_callbacks = create_highlighted_code_with_manual_highlighter()
	local outcome = create_html(code, "lua")
	run_scheduled_callbacks()
	eq(outcome.html, nil) eq(#highlighter_requests, 1) eq(highlighter_requests[1].text_analysis_request.language, "lua")
	highlighter_requests[1].on_result({ discriminator = "not now", error_message = "", retry_after_ms = 5 }) run_scheduled_callbacks()
	eq(outcome.html, nil) eq(#highlighter_requests, 2)
	highlighter_requests[2].on_result(KEYWORD_RESULT) run_scheduled_callbacks()
	eq(outcome.html:match("<pre>.*</pre>"), '<pre><code class="language-lua"><span data-syntax="syntax_keyword">local</span> a = 1</code></pre>')
	eq(#outcome.code_blocks_without_highlighting, 0)
end

function T.code_that_cannot_be_highlighted_is_plain_and_reported()
	local code, highlighter_requests, run_scheduled_callbacks = create_highlighted_code_with_manual_highlighter()
	local outcome = create_html(code, "unknown")
	run_scheduled_callbacks() highlighter_requests[1].on_result({ discriminator = "failed", error_message = "Why" }) run_scheduled_callbacks()
	eq(outcome.html:match("<pre>.*</pre>"), '<pre><code class="language-unknown">local a = 1</code></pre>')
	eq(outcome.code_blocks_without_highlighting[1].missing_highlighting_reason, "Why")
	outcome = create_html(code, nil)
	run_scheduled_callbacks()
	eq(outcome.html:match("<pre>.*</pre>"), "<pre><code>local a = 1</code></pre>") eq(#outcome.code_blocks_without_highlighting, 0) eq(#highlighter_requests, 1)
end

function T.a_window_shows_the_highlighting_when_it_arrives()
	local fonts, ui_state = support.fonts("C"), persistent_state.new(nil)
	local preferences = user_preferences.new(fonts.create_font_list({ assert(fonts.load_face(support.BUNDLED)) }), 1, false)
	local code, highlighter_requests, run_scheduled_callbacks = create_highlighted_code_with_manual_highlighter()
	local page = create_page_with_code("lua", RED_KEYWORD_RULE)
	local test_window = test_windows.new({ user_preferences = preferences, glyphs = support.glyphs(), memory = support.memory, pixel_row_blender = support.pixel_row_blender, ui_state = ui_state, width = 300, height = 100, clock = { now_ms = 0 },
		create_root_element = window_renderer.new({ user_preferences = preferences, ui_state = ui_state, get_page = function() return page end, create_formatted_text_view = function(formatted_text_placement) return formatted_text_views.create_formatted_text_view(formatted_text_placement, code.get_arrived_highlighted_ranges) end }) })
	local function count_red_pixels()
		local surface, count = test_window.surface, 0
		for i = 0, surface.stride * surface.height - 1 do
			local pixel = surface.pixels:get(i)
			if math.floor(pixel / 65536) % 256 > 200 and math.floor(pixel / 256) % 256 < 60 and pixel % 256 < 60 then count = count + 1 end
		end
		return count
	end
	test_window:process_pending_changes() eq(count_red_pixels(), 0)
	run_scheduled_callbacks() highlighter_requests[1].on_result(KEYWORD_RESULT) test_window:process_pending_changes()
	assert(count_red_pixels() > 20, "the keyword isn't red")
end

function T.a_rule_for_highlighted_code_can_only_set_a_color()
	assert(not pcall(style_sheet_css.create_css, create_page_with_code("lua", { font_weight = 700 })))
	assert(pcall(style_sheet_css.create_css, create_page_with_code("lua", RED_KEYWORD_RULE)))
end

return T
