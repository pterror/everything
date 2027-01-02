-- Shows a specimen of a font file, for browser_client.opening_fonts. The browser draws all text with the font file itself.
-- Only runs in a page.
--
--   browser_font_specimen(browser, make_element_document_view) -> a NewSpecimen of browser_client.opening_fonts
--: local browsers = require("web.browser")
--: local faces = require("font.font_face")
--: local font_views = require("pdog.font_views")
--: local font_way = require("pdog.viewers.font")
--: local opening_fonts = require("browser_client.opening_fonts")
--: local page_parts = require("browser_client.javascript_modules")

-- In CSS pixels.
local SAMPLE_FONT_SIZES_PX = { 14, 18, 24, 36, 48, 72 }
-- Characters in each part of the grid. A part gets its content when it is about to be scrolled into view, and requests the names of its characters
-- together, so this must not exceed MOST in lua/pdog/font_views.lua.
local CHARACTERS_PER_GRID_PART = 256
-- CSS pixels. FILL_AHEAD_DISTANCE_PX: how far outside of the visible area parts get their content.
local CHARACTER_CELL_SIZE_PX, FILL_AHEAD_DISTANCE_PX = 52, 800

local SPECIMEN_CSS = [[
:host { overflow: auto; }
section { padding: 0 16px 16px; }
h2, .size { font-size: 0.8em; font-weight: normal; opacity: 0.7; margin: 14px 0 2px; }
h2 b { font-size: 1.2em; font-weight: normal; margin-right: 0.6em; }
.sample { overflow-wrap: anywhere; line-height: normal; }
.axis { display: flex; gap: 0.75em; align-items: center; max-width: 560px; margin-top: 6px; }
.axis input { flex: 1; min-width: 0; accent-color: currentColor; }
.axis output { min-width: 4em; text-align: right; font-variant-numeric: tabular-nums; }
.part { display: grid; grid-template-columns: repeat(auto-fill, ]] .. CHARACTER_CELL_SIZE_PX .. [[px); grid-auto-rows: ]] .. CHARACTER_CELL_SIZE_PX .. [[px; }
.part button { all: unset; display: grid; place-items: center; font: inherit; font-size: 28px; line-height: 1; border-radius: 6px; cursor: pointer; overflow: hidden; }
.part button:hover { background: color-mix(in srgb, currentColor 10%, transparent); }
.part button:focus-visible { outline: 2px solid currentColor; outline-offset: -2px; }
.drawn { font-family: var(--specimen); font-variation-settings: var(--axes, normal); font-feature-settings: var(--features, normal); }
]]

-- A value of font-variation-settings or font-feature-settings. Tags are printable ASCII (OpenType).
local function css_font_settings(values_by_tag)
	--: is(values_by_tag, Map(String, Number))
	--: returns(String)
	local settings = {} --: is(settings, List(String))
	for tag, value in pairs(values_by_tag) do settings[#settings + 1] = '"' .. tag:gsub('["\\]', "\\%0") .. '" ' .. value end
	return #settings > 0 and table.concat(settings, ", ") or "normal"
end

local HEXADECIMAL_DIGITS = { "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "A", "B", "C", "D", "E", "F" }

-- As Unicode writes a code point: "U+" and at least four hexadecimal digits.
local function unicode_code_point_label(code_point)
	--: is(code_point, Number)
	--: returns(String)
	local digits, digit_count, rest = "", 0, code_point
	while rest > 0 or digit_count < 4 do
		local digit = rest % 16
		digits = (HEXADECIMAL_DIGITS[digit + 1] or "") .. digits
		digit_count = digit_count + 1
		rest = (rest - digit) / 16
	end
	return "U+" .. digits
end

return function(browser, make_element_document_view)
	--: is(browser, browsers.Window); is(make_element_document_view, page_parts.MakeElementDocumentView)
	--: returns(opening_fonts.NewSpecimen)
	local document = browser.document
	local specimen_style_sheet = browser.CSSStyleSheet.new()
	specimen_style_sheet.replaceSync(SPECIMEN_CSS)
	local specimen_count = 0

	local function create_html_element(tag_name, text, class_name)
		--: is(tag_name, String); is(text, Optional(String)); is(class_name, Optional(String))
		--: returns(browsers.HTMLElement)
		local node = document.createElement(tag_name)
		if text then node.textContent = text end
		if class_name then node.className = class_name end
		return node
	end

	return function(options)
		--: is(options, opening_fonts.ToShow)
		--: returns(opening_fonts.Specimen)
		specimen_count = specimen_count + 1
		local family = "specimen-" .. specimen_count
		local font = browser.FontFace.new(family, 'url("' .. browser.URL.new(options.address, document.baseURI).href .. '")')
		local specimen_element = create_html_element("div")
		local sample_text_elements = {} --: is(sample_text_elements, List(browsers.HTMLElement))
		for i, size in ipairs(SAMPLE_FONT_SIZES_PX) do
			local node = create_html_element("div", "", "sample drawn")
			node.style.fontSize = size .. "px"
			node.dir = "auto"
			sample_text_elements[i] = node
		end
		specimen_element.style.setProperty("--specimen", '"' .. family .. '"')
		local slider_updates_by_axis_tag = {} --: is(slider_updates_by_axis_tag, Map(String, Function({ Optional(Number) }, {})))
		local font_load_error_message = nil --: is(font_load_error_message, Optional(String))
		document.fonts.add(font)
		font.load()["then"](function() end, function() font_load_error_message = "the browser can't read it" end)

		local fill_functions_by_unfilled_part = {} --: is(fill_functions_by_unfilled_part, Map(browsers.Element, Function({}, {})))
		local parts_visibility_observer = nil --: is(parts_visibility_observer, Optional(browsers.IntersectionObserver))
		local function on_grid_parts_visibility_changed(entries)
			--: is(entries, List(browsers.IntersectionObserverEntry))
			--: returns()
			for _, entry in ipairs(entries) do
				local part = entry.target
				if entry.isIntersecting then
					if parts_visibility_observer then parts_visibility_observer.unobserve(part) end
					local fill_seen_part = fill_functions_by_unfilled_part[part]
					fill_functions_by_unfilled_part[part] = nil
					if fill_seen_part then fill_seen_part() end
				end
			end
		end

		local function fill_character_grid_part(part, code_points)
			--: is(part, browsers.HTMLElement); is(code_points, List(Number))
			--: returns()
			local cells = {} --: is(cells, List(browsers.HTMLElement))
			for i, code_point in ipairs(code_points) do
				local character = browser.String.fromCodePoint(code_point)
				local cell, code_point_label = create_html_element("button", character), unicode_code_point_label(code_point)
				cell.title = code_point_label
				cell.setAttribute("aria-label", code_point_label)
				cell.listen.click(function() options.copy(character) end)
				cells[i] = cell
			end
			part.style.minHeight = ""
			part.replaceChildren()
			for _, cell in ipairs(cells) do part.append(cell) end
			options.names(code_points, function(names)
				--: is(names, List(String))
				for i, cell in ipairs(cells) do
					local name = names[i]
					if name and name ~= "" then
						cell.title = cell.title .. " " .. name
						cell.setAttribute("aria-label", cell.title)
					end
				end
			end)
		end

		local function put_specimen_into_element(node)
			--: is(node, browsers.HTMLElement)
			--: returns()
			local root = node.shadowRoot or node.attachShadow({ mode = "open" })
			root.adoptedStyleSheets = { specimen_style_sheet }
			if specimen_element.parentNode ~= root then root.replaceChildren(specimen_element) end
			-- rootMargin only applies to the root of the observer, so that has to be the element that scrolls.
			if parts_visibility_observer then parts_visibility_observer.disconnect() end
			local observer = browser.IntersectionObserver.new(on_grid_parts_visibility_changed, { root = node, rootMargin = FILL_AHEAD_DISTANCE_PX .. "px" })
			parts_visibility_observer = observer
			for part in pairs(fill_functions_by_unfilled_part) do observer.observe(part) end
		end

		local function show_font_face(face, sections)
			--: is(face, faces.FaceDescription); is(sections, List(font_views.Section))
			--: returns()
			if parts_visibility_observer then parts_visibility_observer.disconnect() end
			fill_functions_by_unfilled_part, slider_updates_by_axis_tag = {}, {}
			local top = create_html_element("section")
			for _, axis in ipairs(face.variation_axes) do
				if not axis.is_hidden and axis.max_axis_value > axis.min_axis_value then
					local row, input_element, shown_value = create_html_element("label", nil, "axis"), create_html_element("input"), create_html_element("output")
					local input = browser.HTMLInputElement.of(input_element)
					if not input then error("the browser made no input element", 0) end
					input_element.setAttribute("type", "range")
					input_element.setAttribute("min", tostring(axis.min_axis_value))
					input_element.setAttribute("max", tostring(axis.max_axis_value))
					input_element.setAttribute("step", "any")
					input_element.listen.input(function() options.set_axis(axis.axis_tag, input.valueAsNumber) end)
					slider_updates_by_axis_tag[axis.axis_tag] = function(set_value)
						--: is(set_value, Optional(Number))
						local value = set_value or axis.default_axis_value
						if input.valueAsNumber ~= value then input.value = tostring(value) end
						shown_value.textContent = tostring(math.floor(value * 10 + 0.5) / 10)
					end
					row.append(create_html_element("span", axis.axis_name ~= "" and axis.axis_name or axis.axis_tag))
					row.append(input_element)
					row.append(shown_value)
					top.append(row)
				end
			end
			for i, size in ipairs(SAMPLE_FONT_SIZES_PX) do
				top.append(create_html_element("div", size .. " px", "size"))
				local sample = sample_text_elements[i]
				if sample then top.append(sample) end
			end
			-- next_code_points returns the next ones in the order of code_point_ranges, which has the first and the last of each range. The sections
			-- count them in the same order.
			local ranges = face.code_point_ranges
			local range_at, code_point = 1, ranges[1] or 0
			local function next_code_points(wanted)
				--: is(wanted, Number)
				--: returns(List(Number))
				local code_points = {} --: is(code_points, List(Number))
				while #code_points < wanted and range_at <= #ranges do
					code_points[#code_points + 1] = code_point
					code_point = code_point + 1
					if code_point > (ranges[range_at + 1] or 0) then
						range_at = range_at + 2
						code_point = ranges[range_at] or 0
					end
				end
				return code_points
			end
			local nodes = { top } --: is(nodes, List(browsers.HTMLElement))
			for _, section in ipairs(sections) do
				local node, heading = create_html_element("section"), create_html_element("h2")
				heading.append(create_html_element("b", section.name))
				heading.insertAdjacentText("beforeend", section.count == 1 and "1 character" or browser.Intl.NumberFormat.new("en").format(section.count) .. " characters")
				node.append(heading)
				local placed_count = 0
				while placed_count < section.count do
					local code_points, part = next_code_points(math.min(CHARACTERS_PER_GRID_PART, section.count - placed_count)), create_html_element("div", nil, "part drawn")
					part.style.minHeight = math.ceil(#code_points / 14) * CHARACTER_CELL_SIZE_PX .. "px"
					fill_functions_by_unfilled_part[part] = function() fill_character_grid_part(part, code_points) end
					if parts_visibility_observer then parts_visibility_observer.observe(part) end
					node.append(part)
					placed_count = placed_count + CHARACTERS_PER_GRID_PART
				end
				nodes[#nodes + 1] = node
			end
			specimen_element.replaceChildren()
			for _, node in ipairs(nodes) do specimen_element.append(node) end
		end

		local specimen_font_preview = {
			font_preview_document_view = make_element_document_view(put_specimen_into_element),
			set_sample_text = function(sample_text)
				--: is(sample_text, String)
				for _, node in ipairs(sample_text_elements) do node.textContent = sample_text end
			end,
			set_variation_and_feature_settings = function(axis_values, feature_values)
				--: is(axis_values, Map(String, Number)); is(feature_values, Map(String, Number))
				specimen_element.style.setProperty("--axes", css_font_settings(axis_values))
				specimen_element.style.setProperty("--features", css_font_settings(feature_values))
				for tag, update_slider in pairs(slider_updates_by_axis_tag) do update_slider(axis_values[tag]) end
			end,
			get_font_load_error_message = function() return font_load_error_message end,
		} --: is(specimen_font_preview, font_way.FontPreview)
		return { specimen_font_preview = specimen_font_preview, show_font_face = show_font_face, close_font_specimen = function()
			if parts_visibility_observer then parts_visibility_observer.disconnect() end
			document.fonts.delete(font)
		end }
	end
end
