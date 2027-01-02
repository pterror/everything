-- What is shown of a document in a window (lua/pages/document_view.lua, window.lua), used as a person does, without a window: the same tests for a Document and for a page of HTML that say the same.
local engine_element = require("pages.engine_element")
local documents = require("documents.document")
local fonts = require("pages.fonts")
local keeping = require("ui.persistent_state")
local neighbors = require("pdog_tests.neighbors")
local persons = require("ui.user_preferences")
local trials = require("ui.test_window")
local document_view = require("pages.document_view")
local document_element = require("pages.document_element")
local support = ...

local samples = require("pdog_tests.document_samples")(support)

local MARKDOWN = [[
# Winter storage

Bulbs keep **longest** in dry sand, see [the table](#how-long) or [a page](https://example.org/bulbs) and [a script](javascript:alert(1)).

- dahlia
- *begonia*, which is a long name for a plant that does not want to stand in a cold room for the whole of the winter, nor in the light

```lua
local days = 40 -- at least
```

## How long

| Plant | Days |
|---|---|
| Dahlia | 120 |
| Begonia | 90 |

> Quoted by nobody.

![A drawing of bulbs](bulbs.png)

Last words: שלום עולם and more.[^1]

[^1]: The note says dahlia, too.
]]
local HTML = [[<!doctype html><title>x</title><h1>Winter storage</h1>
<p>Bulbs keep <strong>longest</strong> in dry sand, see <a href="#how-long">the table</a> or <a href="https://example.org/bulbs">a page</a> and <a href="java&#9;script:alert(1)">a script</a>.</p>
<ul><li>dahlia</li><li><em>begonia</em>, which is a long name for a plant that does not want to stand in a cold room for the whole of the winter, nor in the light</li></ul>
<pre><code>local days = 40 -- at least
</code></pre><h2 id="how-long">How long</h2>
<table><tr><th>Plant</th><th>Days</th></tr><tr><td>Dahlia</td><td>120</td></tr><tr><td>Begonia</td><td>90</td></tr></table>
<blockquote><p>Quoted by nobody.</p></blockquote>
<p><img src="bulbs.png" alt="A drawing of bulbs"></p>
<p>Last words: שלום עולם and more.<sup><a href="#n1">1</a></sup></p><ol><li id="n1">The note says dahlia, too. <a href="#x">↩</a></li></ol>
<script>document.title = "ran"</script><img src="https://example.org/seen.gif">]]

local DOCUMENT_STYLE = { text_color = "#202124", secondary_text_color = "#5f6368", background_color = "#ffffff", raised_background_color = "#f1f3f4", border_color = "#dadce0", accent_color = "#1a5fb4", font_size_px = 16, font_families = "sans-serif", monospace_font_families = "monospace", string_color = "#1e7a34", number_color = "#9a3a00", comment_color = "#6b7075", name_color = "#1a5fb4", insertion_color = "#d8f5dd",
	deletion_color = "#fbe0e0", comment_highlight_color = "#fff2b8" }

local KINDS = {
	page = function(_, text) return { discriminator = "page", html = text or HTML } end,
	document = function(world, text)
		local own = samples.FORMATS.markdown(world)
		return { discriminator = "document", document = world.value(function(told) return own.reader.read_document({ content = text or MARKDOWN, format = assert(documents.find_format_by_name(own.reader.supported_formats, own.format)) }, told) end).value,
			document_page_converter = require("pdog.startup.document_page_converter").create_document_page_converter(), document_page_options = { get_syntax_tree = function() return nil end, get_image_replacement = nil }, get_document_style = function() return DOCUMENT_STYLE end }
	end,
}

local function shown(world, source, options)
	options = options or {}
	local all = support.fonts("C")
	local bundled = assert(all.load_face(support.BUNDLED))
	local own = fonts.create(all, { system_fonts = nil, generic_families = {}, last_resort_face = bundled })
	local followed, clock, kept = {}, { now_ms = 0 }, options.kept or keeping.new(nil)
	local viewing = document_view.create({ fonts = own, math_font_families = {}, is_dark = function() return options.is_dark or false end, load_resource = options.load, decode_image = options.picture, open_link = function(address) followed[#followed + 1] = address end })
	viewing:set_source(source, false)
	local get_screen = function() return { width = 1920, height = 1080, device_pixel_ratio = 1 } end
	local borrowed = options.engine and engine_element.create(viewing, { engine = options.engine, when = options.when, load_page_resource = nil, runs_scripts = false, get_accessible_name = function() return "Bulbs" end, is_dark = function() return false end, font_size_px = 16, open_link = function() end }) or nil
	local part = document_element.create(viewing, { engine_element = borrowed, get_accessible_name = function() return "Bulbs" end, ui_state = kept, scroll_position_key = "bulbs", focus_ring_color = 0xFF1A5FB4, get_screen = get_screen })
	local trial = trials.new({ user_preferences = persons.new(all.create_font_list({ bundled }), 1, false), glyphs = support.glyphs(), memory = support.memory, pixel_row_blender = support.pixel_row_blender, ui_state = kept, width = options.w or 500, height = options.h or 300, clock = clock,
		create_root_element = function() return part:create_element("document", false) end })
	return { borrowed = borrowed, viewing = viewing, part = part, trial = trial, followed = followed, kept = kept, world = world }
end

local function pixels(own)
	local out, surface = {}, own.trial.surface
	for i = 0, surface.width * surface.height - 1 do out[i + 1] = surface.pixels:get(math.floor(i / surface.width) * surface.stride + i % surface.width) end
	return out
end
local function differing(a, b)
	local count = 0
	for i, one in ipairs(a) do if one ~= b[i] then count = count + 1 end end
	return count
end

local CHECKS = {}

function CHECKS.what_there_is(world, source, eq)
	local own = shown(world, source, { h = 3000 })
	own.trial:get_node("heading", "Winter storage")
	own.trial:get_node("listitem", "dahlia")
	own.trial:get_node("cell", "120")
	own.trial:get_node("columnheader", "Plant")
	own.trial:get_node("blockquote", "Quoted by nobody.")
	own.trial:get_node("link", "a page")
	eq(own.viewing:describe_unsupported_features(), nil, "nothing is missing")
	local wanted = {}
	for i, one in ipairs(own.viewing:list_unloaded_resources()) do wanted[i] = one.resource_type .. " " .. one.url end
	eq(table.concat(wanted, "\n"), source.discriminator == "page" and "image bulbs.png\nimage https://example.org/seen.gif" or "image bulbs.png", "not loaded")
end

function CHECKS.links(world, source, eq)
	local own = shown(world, source, { h = 3000 })
	own.trial:press_element("link", "a page")
	own.trial:press_element("link", "a script")
	eq(table.concat(own.followed, " "), "https://example.org/bulbs", "only addresses that lead somewhere")
	-- By keyboard, in their order, and within the document.
	own = shown(world, source, { h = 120 })
	for _ = 1, 3 do own.trial:press_key("tab") end
	own.trial:press_key("enter")
	eq(table.concat(own.followed, " "), "https://example.org/bulbs", "by keyboard")
	own.trial:press_key("tab", "shift")
	own.trial:press_key("enter")
	local heading = own.trial:get_node("heading", "How long")
	eq(heading.drawn_y > -1 and heading.drawn_y < 60, true, "it is at the top: " .. heading.drawn_y)
end

function CHECKS.selecting(world, source, eq)
	local own = shown(world, source, { h = 3000 })
	local first, last = own.trial:get_node("heading", "Winter storage"), own.trial:get_node("blockquote", "Quoted by nobody.")
	own.trial:drag(first.drawn_x + 1, first.drawn_y + first.height - 6, last.drawn_x + 499, last.drawn_y + last.height - 3)
	own.trial:press_key("c", "ctrl")
	eq(own.trial.copied.clipboard:gsub("%s*\n", "\n"), "Winter storage\nBulbs keep longest in dry sand, see the table or a page and a script.\ndahlia\nbegonia, which is a long name for a plant that does not want to stand in a cold room for the whole of the winter, nor in the light\nlocal days = 40 -- at least\nHow long\nPlant\tDays\nDahlia\t120\nBegonia\t90\nQuoted by nobody.", "copied")
	own.trial:double_press_element("listitem", "dahlia")
	eq(#own.viewing:get_selected_text() > 0, true, "a word: " .. own.viewing:get_selected_text())
	own.trial:press_key("escape")
	eq(own.viewing:get_selected_text(), "", "nothing")
	own.trial:press_key("a", "ctrl")
	local all = own.viewing:get_selected_text()
	eq(all:find("Winter storage", 1, true) == 1 and all:find("too.", 1, true) ~= nil, true, "all")
	-- From one line to the next by keyboard.
	own.viewing:set_selection({ text_block_index = 1, byte_offset = 0 }, { text_block_index = 1, byte_offset = 0 })
	for _ = 1, 6 do own.trial:press_key("right", "shift") end
	eq(own.viewing:get_selected_text(), "Winter", "letters")
	own.trial:press_key("end", "shift")
	eq(own.viewing:get_selected_text(), "Winter storage", "to the end of the line")
	own.trial:press_key("down", "shift")
	eq(own.viewing:get_selected_text():find("^Winter storage\nBulbs keep") ~= nil, true, "a line further: " .. own.viewing:get_selected_text())
end

-- Beyond the edge it scrolls on, and what isn't seen any more is copied, too.
function CHECKS.selecting_beyond_the_edge(world, source, eq)
	local own = shown(world, source, { h = 150 })
	local how = { device = "mouse", is_shift_pressed = false, is_ctrl_pressed = false, time_ms = 0 }
	own.trial.input:press_button(30, 60, "left", how)
	own.trial.input:move_pointer(60, 100)
	own.trial.input:move_pointer(200, 230)
	for _ = 1, 200 do own.trial:advance_time(40) end
	own.trial.input:release_button(200, 230)
	own.trial:process_pending_changes()
	eq(own.viewing:get_selected_text():find("120", 1, true) ~= nil and own.viewing:get_selected_text():find("begonia", 1, true) ~= nil, true, "selected: " .. own.viewing:get_selected_text())
	eq(own.trial:find_node("heading", "Winter storage"), nil, "the beginning is out of sight")
end

function CHECKS.searching(world, source, eq)
	local own = shown(world, source, { h = 150 })
	local function count(wanted, ignores_case)
		own.viewing:set_search_text(wanted, ignores_case)
		while not own.viewing:continue_search() do end
		return (own.viewing:get_search_state())
	end
	eq(count("DAHLIA", true), 3, "found")
	eq(count("DAHLIA", false), 0, "with capitals")
	count("dahlia", true)
	local seen = {}
	for i = 1, 4 do
		own.part.searchable_content.move_by_matches(1)
		own.trial:process_pending_changes()
		seen[i] = own.viewing:get_selected_text()
	end
	eq(table.concat(seen, " "), "dahlia Dahlia dahlia dahlia", "one after the other, and again from the first")
	own.part.searchable_content.move_by_matches(-1)
	own.trial:process_pending_changes()
	local found = false
	local function look(node)
		if node.drawn_y > -20 and node.drawn_y < 150 and node.element.control and (node.element.control.name or ""):find("The note says", 1, true) then found = true end
		for _, one in ipairs(node.children) do look(one) end
	end
	look(own.trial.ui.root)
	eq(found, true, "it is in sight")
end

function CHECKS.staying(world, source, eq)
	local own = shown(world, source, { h = 150 })
	own.part:scroll_to_element_id("how-long")
	own.trial:process_pending_changes()
	own.trial:scroll_wheel(50, 50, 7)
	local before = own.trial:get_node("cell", "120")
	local y = before.drawn_y
	own.viewing:set_selection(own.viewing:find_position_at_point(own.viewing:find_leaf_key_of_text_block(1), 0, 0), { text_block_index = 2, byte_offset = 5 })
	local selected = own.viewing:get_selected_text()
	local text = source.discriminator == "page" and HTML:gsub("<li>dahlia</li>", "<li>dahlia</li><li>tulip</li><li>crocus<p>and<p>more</li>") or MARKDOWN:gsub("%- dahlia\n", "- dahlia\n- tulip\n- crocus\n")
	own.viewing:set_source(KINDS[source.discriminator](world, text), false)
	own.trial:process_pending_changes()
	local now = own.trial:get_node("cell", "120")
	eq(math.abs(now.drawn_y - y) < 1.01, true, ("it stays where it was: %s, %s"):format(y, now.drawn_y))
	eq(own.viewing:get_selected_text(), selected, "and so does what is selected")
	-- What was read is itself changed: what follows is where it was, more or less.
	text = text:gsub("Begonia", "Begonias"):gsub("How long", "How many")
	own.viewing:set_source(KINDS[source.discriminator](world, text), false)
	own.trial:process_pending_changes()
	now = own.trial:get_node("cell", "120")
	eq(math.abs(now.drawn_y - y) < 60, true, ("still near: %s, %s"):format(y, now.drawn_y))
end

-- Started again, everything is drawn as it was; another width breaks the lines anew and keeps the place.
function CHECKS.sizes(world, source, eq)
	local own = shown(world, source, { h = 200, w = 500 })
	own.part:scroll_to_element_id("how-long")
	own.trial:process_pending_changes()
	local before = pixels(own)
	own.trial.ui:resize(300, 200, 1)
	own.trial:process_pending_changes()
	eq(own.trial:get_node("heading", "How long").drawn_y < 40, true, "still there")
	own.trial.ui:resize(500, 200, 1)
	own.trial:process_pending_changes()
	eq(differing(before, pixels(own)), 0, "as before")
	local again = shown(world, source, { h = 200, w = 500, kept = keeping.new(own.kept:create_saved_state()) })
	eq(differing(before, pixels(again)), 0, "as before, after a restart")
end

-- What a web page gets: the same, without anything that could ask for more, and with what was loaded in it.
function CHECKS.as_a_web_page(world, source, eq)
	local PNG = "\137PNG\r\n\26\n and so on"
	local own = shown(world, source, { load = function(wanted, told)
		if wanted.url == "bulbs.png" then world.tools.schedule(function() told({ discriminator = "done", value = PNG }) end, 1) else world.tools.schedule(function() told({ discriminator = "failed", why = "no" }) end, 1) end
		return { stop = function() end }
	end })
	own.viewing:create_page()
	local version, done = own.viewing.version, false
	world.tools.schedule(function() done = true end, 20)
	world.run(function() return done end)
	local text, links = require("pages.sandboxed_iframe").create_source(own.viewing:create_page(), "/shown/abc/")
	eq(text:find("data:image/png;base64,iVBORw0KGgoaCiBhbmQgc28gb24=", 1, true) ~= nil or text:find("data:image/png;base64,", 1, true) ~= nil, true, "the picture is in it")
	eq(text:find("document.title", 1, true), nil, "no script")
	eq(text:find('href="javascript', 1, true), nil, "nor in an address")
	eq(links[1], "https://example.org/bulbs", "a link")
	eq(text:find("https://example.org/bulbs", 1, true), nil, "which isn't in the text")
	eq(text:find("Winter storage</h1>", 1, true) ~= nil, true, "the text is there")
end

-- A picture has the size that the page says. If it can't be loaded, its alternative text is shown in full, whatever that size is.
function CHECKS.sized_pictures(world, source, eq)
	local text = 'a <img src="b.png" width="16" height="8" alt="Bulbs in sand"> c'
	local green_pixels = support.memory.UInt32s(64 * 64)
	for i = 0, 64 * 64 - 1 do green_pixels:set(i, 0xFF00FF00) end
	local function pixels_with(load)
		return pixels(shown(world, KINDS[source.discriminator](world, text), { load = load, picture = function(_, told)
			told({ discriminator = "done", value = { pixels = green_pixels, width = 64, height = 64 } })
			return { cancel = function() end }
		end }))
	end
	local function answer(result) return function(_, told)
		told(result)
		return { cancel = function() end }
	end end
	local green = 0
	for _, pixel in ipairs(pixels_with(answer({ discriminator = "done", value = "bytes" }))) do if pixel == 0xFF00FF00 then green = green + 1 end end
	eq(green, 16 * 8, "its size")
	local missing, as_text = pixels_with(answer({ discriminator = "failed", error_message = "no" })), pixels(shown(world, KINDS[source.discriminator](world, "a Bulbs in sand c"), {}))
	eq(differing(missing, as_text), 0, "like text")
end

-- Where the window limits the width of a picture, a document's picture keeps the shape that its sizes give it. A page does what its rules say, as in browsers, which only limit the width.
-- The window asks for the height of the document in each pass of its main loop. A change that this recorded would cause the next pass.
function CHECKS.measuring_the_height(world, source, eq)
	local own = shown(world, source, { w = 500, h = 300 })
	local function get_shown_height(viewing)
		local height = 0
		for _, key in ipairs(viewing:list_leaf_keys()) do height = height + viewing:get_leaf_layout(key).height end
		return height
	end
	local viewing, viewport = own.viewing, own.viewing.viewport
	local change_count, height_at_first, pixels_at_first = viewing.changes.version, get_shown_height(viewing), pixels(own)
	for _, width in ipairs({ viewport.width, 200, 900, 200 }) do
		local measured_height = viewing:measure_content_height(width, math.huge)
		-- Another view of the same document, which has that width.
		local other = shown(world, source, { w = 500, h = 300 }).viewing
		other:set_viewport({ width = width, height = viewport.height, screen_width = viewport.screen_width, screen_height = viewport.screen_height, device_pixel_ratio = viewport.device_pixel_ratio })
		eq(measured_height, get_shown_height(other), "the height at a width of " .. width)
	end
	eq(viewing:measure_content_height(200, 50), 50)
	eq(viewing.changes.version, change_count, "measuring records no change")
	eq(viewing.viewport, viewport)
	eq(get_shown_height(viewing), height_at_first)
	own.trial:process_pending_changes()
	eq(differing(pixels(own), pixels_at_first), 0, "what is shown stays as it is")
end

function CHECKS.limited_pictures(world, source, eq)
	local text = '<img src="b.png" width="4000" height="1000" style="max-width: 100%">'
	local green_pixels = support.memory.UInt32s(64 * 64)
	for i = 0, 64 * 64 - 1 do green_pixels:set(i, 0xFF00FF00) end
	local own = shown(world, KINDS[source.discriminator](world, text), { h = 3000, load = function(_, told)
		told({ discriminator = "done", value = "bytes" })
		return { cancel = function() end }
	end, picture = function(_, told)
		told({ discriminator = "done", value = { pixels = green_pixels, width = 64, height = 64 } })
		return { cancel = function() end }
	end })
	local columns, rows, surface = {}, {}, own.trial.surface
	for i, pixel in ipairs(pixels(own)) do if pixel == 0xFF00FF00 then columns[(i - 1) % surface.width], rows[math.floor((i - 1) / surface.width)] = true, true end end
	local width, height = 0, 0
	for _ in pairs(columns) do width = width + 1 end
	for _ in pairs(rows) do height = height + 1 end
	eq(width > 100 and width < 4000, true, "limited: " .. width)
	if source.discriminator == "page" then eq(height, 1000, "as in browsers")
	else eq(math.abs(height - width / 4) <= 1, true, ("in shape: %d × %d"):format(width, height)) end
end

-- A web engine instead: ours until it is there, and again when it's gone.
function CHECKS.with_an_engine(world, source, eq)
	local opened, hearing, done, points, closed = nil, nil, nil, {}, 0
	local engine = { name = "made up", open_page = function(what, hears, told)
		opened, hearing, done = what, hears, told
		return { stop = function() end }
	end }
	local own = shown(world, source, { engine = engine, when = "always" })
	eq(own.trial:find_node("heading", "Winter storage") ~= nil, true, "ours at first")
	eq(opened.html:find("Winter storage", 1, true) ~= nil, true, "it got the page")
	eq(opened.load_page_resource, nil, "nothing is loaded")
	eq(opened.runs_scripts, false, "no scripts")
	local spoken = { role = "document", name = "", is_focused = false, children = { { role = "heading", name = "From the engine", is_focused = false, rectangle = { x = 10, y = 10, width = 200, height = 30 }, children = {} } } }
	local place = 0
	local view = { resize = function() end, send_pointer_input = function(one) points[#points + 1] = one end, send_key_input = function(e) points[#points + 1] = { pointer_action = "key " .. e.key_name } end, read_selected_text = function(told) told({ discriminator = "done", value = "copied from it" }) return { stop = function() end } end, select_all = function() end,
		read_accessibility_tree = function(told) told({ discriminator = "done", value = spoken }) return { stop = function() end } end, activate = function() end, scroll_into_view = function() end, get_scroll_fraction = function() return place end, scroll_to_fraction = function(to) place = to end, close = function() closed = closed + 1 end }
	local size = opened.viewport
	local px = support.memory.UInt32s(size.width * size.height)
	for i = 0, size.width * size.height - 1 do px:set(i, 0xFF00FF00) end
	hearing.on_frame({ pixels = px, width = size.width, height = size.height })
	done({ discriminator = "done", value = view })
	own.trial:process_pending_changes()
	eq(pixels(own)[1000], 0xFF00FF00, "its picture")
	own.trial:press_element("heading", "From the engine")
	eq(points[#points].pointer_action .. points[#points].x .. " " .. points[#points].y, "up110 25", "pressed where it is in the page")
	own.trial:scroll_wheel(100, 100, 40)
	eq(points[#points].pointer_action .. points[#points].scroll_y, "wheel40", "scrolled")
	own.trial:press_key("c", "ctrl")
	eq(own.trial.copied.clipboard, "copied from it", "copied")
	hearing.on_ended("it fell over")
	own.trial:process_pending_changes()
	eq(own.trial:find_node("heading", "Winter storage") ~= nil, true, "ours again")
	eq(own.borrowed:get_error_message(), "it fell over", "and why")
	-- Only if needed: this page needs none, the next one does.
	opened = nil
	own = shown(world, source, { engine = engine, when = "if needed" })
	eq(opened, nil, "it isn't started")
	own.viewing:set_source({ discriminator = "page", html = "<div style='display: grid'>a</div>" }, false)
	own.trial:process_pending_changes()
	eq(opened ~= nil, true, "now it is")
	eq(own.viewing:describe_unsupported_features(), "Not fully supported on this page: display: grid", "what is missing")
end

-- What is wider than its room is moved from side to side by itself.
function CHECKS.wide(world, source, eq)
	local long = ("long "):rep(60) .. "end"
	local text = source.discriminator == "page" and "<h1>Top</h1><pre>" .. long .. "</pre><p>below</p>" or "# Top\n\n    " .. long .. "\n\nbelow\n"
	local own = shown(world, KINDS[source.discriminator](world, text), {})
	local code, below = own.trial:get_node("code", long), own.trial:get_node("paragraph", "below")
	local before, y = pixels(own), code.drawn_y + 25
	own.trial:scroll_wheel(100, y, 0, 4000)
	eq(differing(before, pixels(own)) > 100, true, "it moved")
	eq(own.trial:get_node("paragraph", "below").drawn_x, below.drawn_x, "but nothing else")
	own.trial:double_press_element("code", long)
	own.trial:press_at(460, y)
	own.trial:press_at(460, y)
	eq(own.viewing:get_selected_text() == "end" or own.viewing:get_selected_text() == "long", true, "what is there now: " .. own.viewing:get_selected_text())
	own.trial:scroll_wheel(100, y, 0, -4000)
	own.viewing:clear_selection()
	own.trial:process_pending_changes()
	eq(differing(before, pixels(own)), 0, "and back")
end

-- Ctrl+F in a window with two documents, of which one is long: our own docs/ui.md, eight times.
function CHECKS.searched(world, source, eq)
	local ours, long = shown(world, source, {}), shown(world, KINDS.document(world, support.read(support.root .. "/docs/ui.md"):rep(8)), {})
	local by_name = { bulbs = ours.part, long = long.part }
	local all = support.fonts("C")
	local person, kept = persons.new(all.create_font_list({ assert(all.load_face(support.BUNDLED)) }), 1, false), keeping.new(nil)
	local page = { title = "Notes", style_sheet = require("ui.style_sheets").create_style_sheet({}), header_elements = {}, main_element = { discriminator = "group", key = "all", children = {
		{ discriminator = "document", key = "one", document_name = "bulbs", accessible_name = "Bulbs" }, { discriminator = "document", key = "two", document_name = "long", accessible_name = "The UI" } } } }
	ours.part.options.ui_state, long.part.options.ui_state = kept, kept:get_scoped_state("long")
	local trial = trials.new({ user_preferences = person, glyphs = support.glyphs(), memory = support.memory, pixel_row_blender = support.pixel_row_blender, ui_state = kept, width = 700, height = 600, clock = { now_ms = 0 },
		create_root_element = require("ui.window_renderer").new({ user_preferences = person, ui_state = kept, get_page = function() return page end, get_document_view = function(name) return by_name[name] end }) })
	local function status()
		local found = nil
		local function look(node)
			if node.element.control and node.element.control.role == "status" then found = node.element.control.name end
			for _, one in ipairs(node.children) do look(one) end
		end
		look(trial.ui.root)
		return found
	end
	eq(status(), nil, "nothing is there of it")
	-- Whoever has the focus is searched, and gets it back.
	trial:press_element("heading", "Winter storage")
	local before = trial.ui.tree_state.focused_path
	trial:press_key("f", "ctrl")
	eq(trial:get_node("textbox", "Find in Bulbs").path, trial.ui.tree_state.focused_path, "the field has the focus")
	eq(status(), "")
	trial:type_text("DAHL")
	eq(status(), "1 of 3: dahlia", "the first from there on")
	eq(ours.viewing:get_selected_text(), "dahl")
	trial:press_key("enter")
	eq(status(), "2 of 3: Dahlia")
	eq(trial:get_node("textbox", "Find in Bulbs").path, trial.ui.tree_state.focused_path, "it keeps the focus")
	trial:press_element("button", "Next")
	eq(status(), "3 of 3: " .. (source.discriminator == "page" and "The note says dahlia, too. ↩" or "The note says dahlia, too. ↩"))
	trial:press_key("f3")
	eq(status(), "1 of 3: dahlia", "round the end")
	trial:press_key("f3", "shift")
	eq(status():match("^3 of 3") ~= nil, true, "and back")
	-- Another text; what isn't there.
	trial:press_key("f", "ctrl")
	trial:type_text("nowhere")
	eq(status(), "No results")
	trial:press_key("f", "ctrl")
	trial:type_text("longest")
	eq(status():match("^1 of 1") ~= nil, true, status())
	-- What is written there changes: nobody is moved, and it's counted again.
	local changed = source.discriminator == "page" and { discriminator = "page", html = "<h1>Longest</h1><p>one</p>" .. HTML } or KINDS.document(world, "# Longest\n\none\n\n" .. MARKDOWN)
	ours.viewing:set_source(changed, true)
	trial:advance_time(10)
	trial:advance_time(10)
	eq(status():match("^2 of 2") ~= nil, true, status())
	eq(ours.viewing:get_selected_text(), "longest")
	trial:press_key("escape")
	eq(status(), nil, "closed")
	eq(trial.ui.tree_state.focused_path, before, "the focus is back")
	eq(ours.viewing:get_selected_text(), "longest", "what was found is still chosen")
	eq(ours.viewing:get_search_state(), 0, "and nothing is marked")
	-- The other one, which takes several steps. The text that was looked for before is still there.
	local two = trial:get_node("document", "Bulbs")
	trial:press_at(two.drawn_x + 30, two.drawn_y + two.height + 40)
	trial:press_key("f", "ctrl")
	trial:get_node("textbox", "Find in The UI")
	trial:type_text("screen reader")
	eq(status():find("^%d+ of %d+%+") ~= nil or status() == "Searching…", true, "in parts: " .. status())
	for _ = 1, 200 do trial:advance_time(1) end
	local count = tonumber(status():match("of (%d+):"))
	local text = support.read(support.root .. "/docs/ui.md"):rep(8):lower():gsub("%s+", " ")
	local _, wanted = text:gsub("screen reader", "")
	eq(count, wanted, status())
	eq(status():match("^1 of") ~= nil, true, status())
	trial:press_key("tab")
	trial:press_key("tab")
	trial:press_key("escape")
	eq(status(), nil, "closed from its buttons")
	eq(trial.ui.tree_state.focused_path:find("two", 1, true) ~= nil, true, "back in the other one")
end

-- As a thing of a page (ui.page_description): in a window with a bar beside it, and in a web page as a frame. The same page for both.
function CHECKS.in_a_page_of_ours(world, source, eq)
	local names = {}
	local function page_of(is_main)
		local text = { discriminator = "text", key = "text", text = "Beside it" }
		local document = { discriminator = "document", key = "text of it", document_name = "bulbs", accessible_name = "Bulbs" }
		return { title = "Notes", style_sheet = require("ui.style_sheets").create_style_sheet({}), header_elements = { text }, main_element = is_main and document or { discriminator = "group", key = "all", children = { document } } }
	end
	for _, is_main in ipairs({ true, false }) do
		-- Where one is in it is kept, so each gets its own.
		local own, page = shown(world, source, {}), page_of(is_main)
		local all = support.fonts("C")
		local person = persons.new(all.create_font_list({ assert(all.load_face(support.BUNDLED)) }), 1, false)
		local kept = keeping.new(nil)
		local root = require("ui.window_renderer").new({ user_preferences = person, ui_state = kept, get_page = function() return page end, get_document_view = function(name)
			names[#names + 1] = name
			return own.part
		end })
		local trial = trials.new({ user_preferences = person, glyphs = support.glyphs(), memory = support.memory, pixel_row_blender = support.pixel_row_blender, ui_state = kept, width = 600, height = 260, clock = { now_ms = 0 }, create_root_element = root })
		eq(names[#names], "bulbs")
		local whole, heading = trial:get_node("document", "Bulbs"), trial:get_node("heading", "Winter storage")
		eq(whole.width > 500 and whole.width < 600, true, "its bar is beside it")
		eq(whole.height > (is_main and 200 or 100), true, "how high it is: " .. whole.height)
		local before = heading.drawn_y
		trial:scroll_wheel(100, heading.drawn_y + 5, 30)
		eq(trial:get_node("heading", "Winter storage").drawn_y, before - 30, "scrolled")
		eq(trial:get_node("document", "Bulbs").drawn_y, whole.drawn_y, "in it, not with it")
		local text = require("ui.page").create_html(page, { language = "en", is_right_to_left = false, max_table_rows = 1, style_sheet_urls = {}, get_document_url = function(name) return "shown/" .. name .. "/" end })
		eq(text:find('<iframe [^>]*src="shown/bulbs/"') ~= nil and text:find('sandbox="allow-same-origin"', 1, true) ~= nil and text:find('title="Bulbs"', 1, true) ~= nil, true, text)
	end
	for _, address in ipairs({ "//evil.example/", "/\\evil.example/", "https://evil.example/", "javascript:alert(1)", "/\t/evil.example/" }) do
		eq(not pcall(function() require("ui.page").create_html(page_of(true), { language = "en", is_right_to_left = false, max_table_rows = 1, style_sheet_urls = {}, get_document_url = function() return address end }) end), true, address)
	end
end

-- What is drawn piece by piece is what is drawn at once.
function CHECKS.scrolled(world, source, eq)
	local whole, part = shown(world, source, { h = 2000 }), shown(world, source, { h = 200 })
	local w, all = 500, pixels(whole)
	for step = 1, 6 do
		local place = part.kept:get_scroll_position("bulbs")
		local top = whole.part.leaf_positions[place.item_key].y - place.item_offset_px
		local own, count = pixels(part), 0
		for i, one in ipairs(own) do if one ~= all[i + top * w] then count = count + 1 end end
		eq(count, 0, "different pixels after step " .. step)
		part.trial:scroll_wheel(50, 50, 67)
	end
end

local IMPLS = {}
for kind, make in pairs(KINDS) do IMPLS[kind] = function(world) return make(world) end end

return neighbors.each(support, IMPLS, CHECKS)
