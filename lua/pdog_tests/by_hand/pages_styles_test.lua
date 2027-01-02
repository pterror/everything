-- What elements look like by lua/pages/styles.lua, and what it says it doesn't do: against what a browser says of the same random pages. Whatever differs has to be among what is outside of the
-- subset, so that nothing goes wrong without a word.
local handed = require("pdog_tests.handed")
local support = ... or error("lua/pdog_tests/run.lua runs this", 0)
--: is(support, handed.Support)
local css = require("pages.css")
local eq = support.eq
local html = require("pages.html")
local json = require("web.json")
local known_values = require("pages.browser_css_values")
local media = require("pages.media")
local properties = require("pages.properties")
local styles = require("pages.styles")
local tree = require("pages.dom_tree")
local values = require("pages.css_values")

local T = {}

--: local Style = properties.Style

local function setting_of(w)
	--: is(w, Number)
	--: returns(media.MediaEnvironment)
	return { viewport_width = w, viewport_height = 600, screen_width = 1920, screen_height = 1080, device_pixel_ratio = 1, prefers_dark = false, default_font_size = 16, get_zero_width_ratio = function(families) return families[1] == "monospace" and 0.602 or 0.5 end }
end

local random_from = require("pdog_tests.seeded_random_integers")

local function words_of(text)
	--: is(text, String)
	--: returns(List(String))
	local all = {}
	--: is(all, List(String))
	for one in text:gmatch("%S+") do all[#all + 1] = one end
	return all
end

-- As a browser writes it -----------------------------------------------------------------------------------------------------

local function number(value)
	--: is(value, Number)
	--: returns(String)
	return ("%.10g"):format(math.floor(value * 100 + 0.5) / 100 + 0)
end
local function length(value, none)
	--: is(value, Optional(values.Length)); is(none, String)
	--: returns(String)
	if not value then return none end
	if value.percentage == 0 then return number(value.px) .. "px" end
	if value.px == 0 then return number(value.percentage) .. "%" end
	return "calc(" .. number(value.percentage) .. "% + " .. number(value.px) .. "px)"
end
local function color(value)
	--: is(value, Number)
	--: returns(String)
	return ("%08x"):format(value)
end
local function shadows(all, own)
	--: is(all, List(properties.Shadow)); is(own, Style)
	--: returns(String)
	if #all == 0 then return "none" end
	local out = {}
	--: is(out, List(String))
	for i, one in ipairs(all) do
		out[i] = color(one.color or own.color) .. " " .. number(one.x) .. "px " .. number(one.y) .. "px " .. number(one.blur) .. "px" .. (one.spread ~= math.huge and " " .. number(one.spread) .. "px" or "") .. (one.is_inset and " inset" or "")
	end
	return table.concat(out, ", ")
end
local function corner(value)
	--: is(value, properties.CornerRadius)
	--: returns(String)
	local across, down = length(value.horizontal, ""), length(value.vertical, "")
	return across == down and across or across .. " " .. down
end

local function pieces(style, is_beside)
	--: is(style, Optional(Style)); is(is_beside, Boolean)
	--: returns(String)
	if not style or not style.content_items then return is_beside and "none" or "normal" end
	local out = {}
	--: is(out, List(String))
	for i, one in ipairs(style.content_items) do out[i] = one.discriminator == "text" and '"' .. one.text:gsub('[\\"]', "\\%0") .. '"' or one.discriminator end
	return table.concat(out, " ")
end

local function families(all)
	--: is(all, List(String))
	--: returns(String)
	local out = {}
	--: is(out, List(String))
	for i, one in ipairs(all) do out[i] = one:find("^[%a_-][%w_ -]*$") and not one:find(" ") and one or '"' .. one .. '"' end
	return table.concat(out, ", ")
end

local function lines(all)
	--: is(all, List(String))
	--: returns(String)
	local out, has = {}, {}
	--: is(out, List(String)); is(has, Set(String))
	for _, one in ipairs(all) do has[one] = true end
	for _, one in ipairs({ "underline", "overline", "line-through" }) do if has[one] then out[#out + 1] = one end end
	return #out > 0 and table.concat(out, " ") or "none"
end

local function written(style)
	--: is(style, Style)
	--: returns(Map(String, String))
	local plain = number
	return { ["margin-top"] = length(style.margin_top, "auto"), ["margin-right"] = length(style.margin_right, "auto"), ["margin-bottom"] = length(style.margin_bottom, "auto"), ["margin-left"] = length(style.margin_left, "auto"),
		["padding-top"] = length(style.padding_top, ""), ["padding-right"] = length(style.padding_right, ""), ["padding-bottom"] = length(style.padding_bottom, ""), ["padding-left"] = length(style.padding_left, ""),
		width = length(style.width, "auto"), height = length(style.height, "auto"), ["min-width"] = length(style.min_width, ""), ["min-height"] = length(style.min_height, ""), ["max-width"] = length(style.max_width, "none"),
		["max-height"] = length(style.max_height, "none"), ["border-top-left-radius"] = corner(style.border_top_left_radius), ["border-bottom-right-radius"] = corner(style.border_bottom_right_radius),
		["font-size"] = plain(properties.get_used_font_size(style)) .. "px", ["line-height"] = style.line_height_factor and plain(style.line_height_factor) or style.line_height_px and plain(style.line_height_px) .. "px" or "normal", ["text-indent"] = length(style.text_indent, ""),
		["letter-spacing"] = plain(style.letter_spacing) .. "px", ["word-spacing"] = plain(style.word_spacing) .. "px", ["vertical-align"] = style.vertical_align == "length" and length(style.vertical_align_offset, "") or style.vertical_align,
		["tab-size"] = style.tab_size_px and plain(style.tab_size_px) .. "px" or plain(style.tab_size), ["text-underline-offset"] = style.text_underline_offset and plain(style.text_underline_offset) .. "px" or "auto",
		color = color(style.color), ["background-color"] = color(style.background_color), ["border-top-color"] = color(style.border_top.color or style.color), ["border-right-color"] = color(style.border_right.color or style.color),
		["border-bottom-color"] = color(style.border_bottom.color or style.color), ["border-left-color"] = color(style.border_left.color or style.color), ["text-decoration-color"] = color(style.text_decoration_color or style.color),
		display = style.display, direction = style.is_rtl and "rtl" or "ltr", ["box-sizing"] = style.has_border_box and "border-box" or "content-box", ["font-weight"] = plain(style.font_weight), ["font-style"] = style.is_italic and "italic" or "normal",
		["font-family"] = families(style.font_families), visibility = style.is_visible and "visible" or "hidden", ["overflow-x"] = style.overflow_x, ["overflow-y"] = style.overflow_y,
		["text-align"] = (style.aligns_descendant_blocks and "-webkit-" or "") .. style.text_align, ["text-transform"] = style.text_transform, ["text-decoration-line"] = lines(style.text_decoration_lines),
		["text-decoration-style"] = style.text_decoration_style, ["white-space"] = style.white_space, ["overflow-wrap"] = style.overflow_wrap, ["word-break"] = style.word_break,
		["list-style-type"] = style.list_style_type == "text" and '"' .. style.list_style_text .. '"' or style.list_style_type, ["list-style-position"] = style.is_marker_inside and "inside" or "outside",
		["border-collapse"] = style.has_collapsed_borders and "collapse" or "separate", ["border-spacing"] = plain(style.border_spacing_x) .. "px" .. (style.border_spacing_x ~= style.border_spacing_y and " " .. plain(style.border_spacing_y) .. "px" or ""), ["caption-side"] = style.is_caption_at_bottom and "bottom" or "top",
		["empty-cells"] = style.hides_empty_cells and "hide" or "show", ["table-layout"] = style.has_fixed_table_layout and "fixed" or "auto", position = style.is_relatively_positioned and "relative" or "static", opacity = plain(style.opacity),
		["unicode-bidi"] = style.unicode_bidi, ["border-top-style"] = style.border_top.style, ["border-right-style"] = style.border_right.style, ["border-bottom-style"] = style.border_bottom.style,
		["border-left-style"] = style.border_left.style, ["border-top-width"] = plain(style.border_top.width) .. "px", ["border-left-width"] = plain(style.border_left.width) .. "px",
		["box-shadow"] = shadows(style.box_shadows, style), content = pieces(style, false) }
end

-- What a mark is about, so that a difference there is no surprise. nil: it can be anything.
local function about(mark, into)
	--: is(mark, styles.UnsupportedFeature); is(into, Set(String))
	--: returns()
	local name, value = mark.description:match("^([%w%-_]+): ?(.*)$")
	if type(name) ~= "string" or type(value) ~= "string" then
		into["*"] = true
		return
	end
	name = name:lower()
	if name:sub(1, 2) == "--" or name == "all" or value:find("var(", 1, true) then into["*"] = true end
	into[name] = true
	for _, one in ipairs(properties.parse_declaration(name, css.tokenize(value), true)) do
		into[properties.get_physical_property(one.name, false)] = true
		into[properties.get_physical_property(one.name, true)] = true
	end
	if into["font-size"] or into["font-family"] or into.direction or into["color-scheme"] then into["*"] = true end
	if into.float or into.position then for _, one in ipairs({ "display", "vertical-align", "margin-left", "margin-right" }) do into[one] = true end end
	for _, side in ipairs({ "top", "left" }) do if into["border-" .. side .. "-style"] then into["border-" .. side .. "-width"] = true end end
	if into["text-wrap"] then into["white-space"] = true end
	if into["writing-mode"] or into.zoom or into["font-size-adjust"] then into["*"] = true end
	-- What an element is and how it's cut also changes other things of it.
	if into["overflow-x"] or into["overflow-y"] then into["overflow-x"], into["overflow-y"] = true, true end
	if into.color or into["-webkit-text-fill-color"] then
		for _, side in ipairs({ "top", "right", "bottom", "left" }) do into["border-" .. side .. "-color"] = true end
		into["background-color"], into["box-shadow"], into["text-decoration-color"] = true, true, true
	end
end

-- Random pages ----------------------------------------------------------------------------------------------------------------

local TAGS = words_of("div p span b i em strong ul ol li table tr td th a h1 h2 h5 pre code blockquote small sup q font center hr img dl dd section mark u s abbr details summary")
local CLASSES = words_of("a b c d")
local ATTRIBUTES = { 'align="center"', 'align="left"', 'align="right"', 'bgcolor="#ff0"', 'bgcolor="chucknorris"', 'width="50%"', 'width="120"', 'height="30"', 'border="1"', 'cellpadding="4"', 'cellspacing="0"', 'color="green"', 'size="2"', 'size="+1"', 'face="Georgia, serif"', 'dir="rtl"',
	'dir="auto"', 'type="a"', 'valign="top"', 'nowrap', 'href="#x"', 'title="t"', 'lang="de"', "hidden", 'noshade' }
--: is(ATTRIBUTES, List(String))
local ALIGNED = { div = true, p = true, h1 = true, h2 = true, h5 = true, table = true, td = true, tr = true, th = true, img = true, hr = true }
--: is(ALIGNED, Set(String))
local LENGTHS = words_of("0 1px 2.5px 10px 1em 0.5rem 2ch 3pt 10% 50% -4px -1em 1in 2vw 5 1.5 -3 0.3 calc(10px+5%) 100px 3foo 2vmin")
-- Left out is "-webkit-border-radius: a b" with var() in it, which Chromium takes for one of the other kind.
local COLORS = words_of("red #123 #1234 #aabbcc #aabbccdd rgb(1,2,3) rgba(10%,20%,30%,0.5) hsl(120,50%,50%) hsla(1.2rad,100%,20%,.3) transparent currentcolor #12 blue Green rgb(300,-5,0) rgb(1,2)")
local SELECTORS = words_of(".a .b .c.d #x div span p>b li:first-child *:not(.a) .a~.b .b+* li:nth-child(2n+1) td:last-child :is(.a,#x) a:link a:hover [class] [class~=c] [align=center] :root body p:only-child " ..
	"b:first-of-type :nth-last-child(2) :empty .a::before .b::after .c:before p::first-letter :has(b) :where(.d) li::marker :foo .a:foo td:nth-of-type(even) .a:is(div,:foo) ::selection p::-webkit-foo")

local function random_value(name, random)
	--: is(name, String); is(random, Function({ Number }, { Number }))
	--: returns(String)
	local function one_of(all)
		--: is(all, List(String))
		--: returns(String)
		return all[random(#all)] or ""
	end
	local taken = {}
	--: is(taken, List(String))
	for word in pairs(known_values.accepted_keywords_by_property[name] or {}) do if not word:find("^<") then taken[#taken + 1] = word end end
	table.sort(taken)
	local function part()
		local what = random(20)
		if name:find("color") or name == "background" then
			if what < 14 then return one_of(COLORS) end
		elseif what < 4 then return one_of(COLORS) end
		if what < 13 and #taken > 0 then return one_of(taken) end
		if what < 19 then return (one_of(LENGTHS):gsub("%+", " + ")) end
		if what == 19 then return '"x"' end
		return one_of({ "solid", "none", "auto", "inherit", "initial", "unset", "bold", "var(--x)", "var(--y, 3px)", "url(a.png)", "nonsense", "inset", "1px/2", "," })
	end
	local out = { part() }
	--: is(out, List(String))
	while random(3) == 1 and #out < 5 do out[#out + 1] = part() end
	return table.concat(out, " ")
end

local NAMES = properties.list_property_names()

local function random_declarations(random, most)
	--: is(random, Function({ Number }, { Number })); is(most, Number)
	--: returns(String)
	local out = {}
	--: is(out, List(String))
	for i = 1, random(most) do
		local name = NAMES[random(#NAMES)] or ""
		local value = random_value(name, random)
		if random(12) == 1 then name = name:upper() end
		if name:lower() == "-webkit-border-radius" and value:find("var(", 1, true) then name = "border-radius" end
		out[i] = name .. ":" .. value .. (random(8) == 1 and " !important" or "")
	end
	if random(8) == 1 then out[#out + 1] = "--x:" .. (random(2) == 1 and "5px" or "red") end
	return table.concat(out, ";")
end

local function random_page(random)
	--: is(random, Function({ Number }, { Number }))
	--: returns(String)
	local out = { random(4) == 1 and "" or "<!doctype html>", "<style>" }
	--: is(out, List(String))
	for _ = 1, random(8) do
		local all = {}
		--: is(all, List(String))
		for i = 1, random(2) do
			local selector = SELECTORS[random(#SELECTORS)] or ""
			if random(4) == 1 then selector = (SELECTORS[random(#SELECTORS)] or "") .. " " .. selector end
			all[i] = selector
		end
		local rule = table.concat(all, ",") .. "{" .. random_declarations(random, 4) .. "}"
		if random(6) == 1 then rule = "@media " .. (({ "(max-width: 700px)", "(min-width:700px)", "screen", "print", "only screen and (max-width: 50em)", "(width >= 800px)", "not all", "(prefers-color-scheme: dark)", "(400px < width <= 800px)", "(foo: bar)" })[random(10)] or "") .. "{" .. rule .. "}" end
		out[#out + 1] = rule
	end
	out[#out + 1] = "</style><body>"
	local open = {}
	--: is(open, List(String))
	for _ = 1, 6 + random(20) do
		if random(3) == 1 and #open > 0 then out[#out + 1] = "</" .. (table.remove(open) or "") .. ">"
		else
			local tag = TAGS[random(#TAGS)] or ""
			local attributes = ""
			if random(2) == 1 then attributes = attributes .. ' class="' .. (CLASSES[random(4)] or "") .. " " .. (CLASSES[random(4)] or "") .. '"' end
			if random(8) == 1 then attributes = attributes .. ' id="x"' end
			for _ = 1, random(3) - 1 do
				local attribute = ATTRIBUTES[random(#ATTRIBUTES)] or ""
				-- Without a picture, it's laid out as the text that stands for it.
				if tag == "img" and attribute:find("^[wh]") then attribute = "" end
				-- Chromium moves the text of any element that has it, which neither the standard nor Firefox does.
				if not attribute:find("^v?align") or ALIGNED[tag] and (tag == "tr" or tag == "td" or tag == "th" or not attribute:find("^v")) then attributes = attributes .. " " .. attribute end
			end
			if random(3) == 1 then attributes = attributes .. " style='" .. random_declarations(random, 3):gsub("'", "") .. "'" end
			out[#out + 1] = "<" .. tag .. attributes .. ">" .. (random(3) == 1 and "\215\169\215\156 x" or "x")
			if tag ~= "hr" and tag ~= "img" then open[#open + 1] = tag end
		end
	end
	return table.concat(out)
end

-- Whether two values only differ by how the numbers in them were rounded.
local function is_near(a, b)
	--: is(a, String); is(b, String)
	--: returns(Boolean)
	if (a:gsub("%-?[%d.]+", "#")) ~= (b:gsub("%-?[%d.]+", "#")) then return false end
	local others = {}
	--: is(others, List(Number))
	for one in b:gmatch("%-?[%d.]+") do others[#others + 1] = tonumber(one) or 0 end
	local i = 0
	for one in a:gmatch("%-?[%d.]+") do
		i = i + 1
		if math.abs((tonumber(one) or 0) - (others[i] or 0)) > 0.03 then return false end
	end
	return true
end

local function fields_of(value)
	--: is(value, Optional(json.Json))
	--: returns(Map(String, json.Json))
	if type(value) == "table" and value.discriminator == "object" then return value.fields end
	return {}
end
local function items_of(value)
	--: is(value, Optional(json.Json))
	--: returns(List(json.Json))
	if type(value) == "table" and value.discriminator == "list" then return value.items end
	return {}
end

-- PAGES=5000 SEED=2 for more and others.
function T.random_styles_are_what_chromium_says()
	local bun = support.program("BUN", "bun")
	local browser = support.program("CHROMIUM", "chromium")
	local random, pages, quoted, asked = random_from(support.setting("SEED", 1)), {}, {}, {}
	--: is(pages, List(String)); is(quoted, List(String)); is(asked, List(String))
	for i = 1, support.setting("PAGES", 200) do
		pages[i] = random_page(random)
		quoted[i] = json.serialize_text(pages[i] or "")
	end
	local wanted_marks = {}
	--: is(wanted_marks, List(String))
	-- What we make of them.
	--: Made = { element = tree.Element, computed = styles.ComputedStyle, styling = styles.Styling }
	local made = {}
	--: is(made, List(List(Made)))
	local marks_seen = {}
	--: is(marks_seen, Set(String))
	for i, source in ipairs(pages) do
		local page = html.parse_page(source)
		local styling = styles.create_styling(styles.load(page, {}), setting_of(800))
		local list = {}
		--: is(list, List(Made))
		local all = { page.root }
		--: is(all, List(tree.Element))
		for _, one in ipairs(tree.list_descendant_elements(page.root)) do all[#all + 1] = one end
		for k, element in ipairs(all) do
			local computed = styling.get_computed_style(element)
			list[k] = { element = element, computed = computed, styling = styling }
			for _, mark in ipairs(computed.unsupported_features) do
				local name, value = mark.description:match("^([%w%-_]+): ?(.*)$")
				if type(name) == "string" and type(value) == "string" and mark.condition == "" and not value:find("var(", 1, true) and not value:find(";", 1, true) and not mark.description:find("; ", 1, true) and not marks_seen[mark.description] and page.quirks_mode ~= "quirks" then
					marks_seen[mark.description] = true
					asked[#asked + 1], wanted_marks[#wanted_marks + 1] = "[" .. json.serialize_text(name) .. "," .. json.serialize_text(value) .. "]", mark.description
				end
			end
		end
		made[i] = list
	end
	local directory = support.directory()
	directory.write("pages.json", "[" .. table.concat(quoted, ",") .. "]")
	directory.write("values.json", "[" .. table.concat(asked, ",") .. "]")
	local went_well, printed = support.run(60, bun, support.root .. "/data/tests/pages/styled.mjs", browser, directory.path)
	local said, taken = went_well and directory.read("styles.json") or "[]", went_well and directory.read("taken.json") or "[]"
	directory.remove()
	assert(went_well, printed)
	local theirs = items_of(json.parse(said))
	eq(#theirs, #pages, "the pages that Chromium read")
	local wrong, count, seen_wrong, compared = {}, 0, {}, 0
	--: is(wrong, List(String)); is(seen_wrong, Set(String))
	for i, list in ipairs(made) do
		local elements = items_of(theirs[i])
		eq(#elements, #list, "the elements of " .. (pages[i] or ""))
		local unsure = {}
		--: is(unsure, Map(tree.Element, Set(String)))
		for k, one in ipairs(list) do
			local element, own = one.element, fields_of(elements[k])
			local not_sure = {}
			--: is(not_sure, Set(String))
			local parent = element.parent
			-- Everything can come from what is around it: "inherit" is said of anything.
			for name in pairs(parent and unsure[parent] or {}) do not_sure[name] = true end
			for _, mark in ipairs(one.computed.unsupported_features) do about(mark, not_sure) end
			local style = one.computed.style
			local got = written(style)
			for _, which in ipairs({ "before", "after" }) do
				local beside = one.styling.get_pseudo_element_style(element, which == "before" and "before" or "after")
				got[which] = pieces(beside and beside.style, true)
				for _, mark in ipairs(beside and beside.unsupported_features or {}) do
					if mark.description:find("^content") or mark.description:find("^all") or mark.description:find("^%-%-") then not_sure[which] = true end
				end
			end
			unsure[element] = not_sure
			for name, value in pairs(got) do
				local want = own[name]
				if type(want) == "string" and not not_sure["*"] and not not_sure[name] then
					if want == "normal" and (name == "letter-spacing" or name == "word-spacing") then want = "0px" end
					if name == "white-space" and want == "nowrap" then want = "nowrap" end
					compared = compared + 1
					local edge = name == "border-top-width" and style.border_top or style.border_left
					-- Without a line, browsers don't agree on whether an edge has a width.
					local is_nothing = name:find("^border%-%a+%-width$") and (want == "0px" or want == "0") and (edge.style == "none" or edge.style == "hidden")
					if want ~= value and not is_nothing and not is_near(want, value) and not (name == "text-underline-offset" and want:find("%", 1, true)) then
						count = count + 1
						local key = name .. ": " .. want .. " and not " .. value
						if not seen_wrong[key] and #wrong < 30 then
							seen_wrong[key] = true
							wrong[#wrong + 1] = key .. " of <" .. element.name .. "> " .. k .. " in\n" .. (pages[i] or "") .. "\n"
						end
					end
				end
			end
		end
	end
	assert(count == 0, count .. " of " .. compared .. " values are wrong:\n" .. table.concat(wrong, "\n"))
	assert(compared > 10000, "only " .. compared .. " values were compared")
	-- The other way around: what the browser doesn't take isn't outside, it's nothing.
	local too_much = {}
	--: is(too_much, List(String))
	for i, one in ipairs(items_of(json.parse(taken))) do
		if one == false then too_much[#too_much + 1] = wanted_marks[i] end
	end
	if support.setting("SHOW", 0) == 1 then error(#too_much .. " of " .. #wanted_marks .. " marks are of what the browser doesn't take:\n" .. table.concat(too_much, "\n")) end
end

return T
