-- The user agent style sheet and presentational hints of the HTML standard, "Rendering", as browsers implement them.
local bidi = require("unicode.bidi")
local utf8 = require("unicode.utf8")
local tree = require("pages.dom_tree")
local values = require("pages.css_values")

local M = {}

--: local Element = tree.Element

M.STYLE_SHEET = [[
html, body { display: block }
address, blockquote, center, dialog, div, figure, figcaption, footer, form, header, hr, legend, listing, main, p, plaintext, pre, search, xmp, article, aside, h1, h2, h3, h4, h5, h6, hgroup, nav, section,
	dir, dd, dl, dt, menu, ol, ul, fieldset, optgroup, option { display: block; unicode-bidi: isolate }
:where(summary) { display: block; unicode-bidi: isolate }
details { display: block }
area, base, basefont, datalist, head, link, meta, noembed, noframes, param, rp, script, style, template, title, [hidden], dialog:not([open]) { display: none }
body { margin: 8px }
blockquote, figure, listing, p, plaintext, pre, xmp, dl, dir, menu, ol, ul { margin-top: 1em; margin-bottom: 1em }
blockquote, figure { margin-left: 40px; margin-right: 40px }
address, cite, dfn, em, i, var { font-style: italic }
listing, plaintext, pre, xmp { font-family: monospace; white-space: pre }
code, kbd, samp, tt { font-family: monospace }
dialog { border: solid; padding: 1em; background-color: canvas; color: canvastext }
a:any-link { color: linktext; text-decoration: underline }
b, strong { font-weight: bolder }
big { font-size: larger }
small, sub, sup { font-size: smaller }
sub { vertical-align: sub }
sup { vertical-align: super }
ruby { display: ruby }
rt { display: ruby-text }
ins, u { text-decoration: underline }
del, s, strike { text-decoration: line-through }
mark { background-color: yellow; color: black }
abbr[title], acronym[title] { text-decoration: dotted underline }
q::before { content: open-quote }
q::after { content: close-quote }
nobr { white-space: nowrap }
bdi, output, [dir=ltr], [dir=rtl] { unicode-bidi: isolate }
bdo, bdo[dir] { unicode-bidi: isolate-override }
[dir=ltr] { direction: ltr }
[dir=rtl] { direction: rtl }
center { text-align: -webkit-center }
h1 { margin-top: 0.67em; margin-bottom: 0.67em; font-size: 2em; font-weight: bold }
h2 { margin-top: 0.83em; margin-bottom: 0.83em; font-size: 1.5em; font-weight: bold }
h3 { margin-top: 1em; margin-bottom: 1em; font-size: 1.17em; font-weight: bold }
h4 { margin-top: 1.33em; margin-bottom: 1.33em; font-weight: bold }
h5 { margin-top: 1.67em; margin-bottom: 1.67em; font-size: 0.83em; font-weight: bold }
h6 { margin-top: 2.33em; margin-bottom: 2.33em; font-size: 0.67em; font-weight: bold }
dd { margin-inline-start: 40px }
dir, menu, ol, ul { padding-inline-start: 40px }
:is(dir, dl, menu, ol, ul) :is(dir, dl, menu, ol, ul) { margin-top: 0; margin-bottom: 0 }
li { display: list-item; unicode-bidi: isolate }
dir, menu, ul { list-style-type: disc }
ol { list-style-type: decimal }
:is(dir, menu, ol, ul) :is(dir, menu, ul) { list-style-type: circle }
:is(dir, menu, ol, ul) :is(dir, menu, ol, ul) :is(dir, menu, ul) { list-style-type: square }
table { display: table; box-sizing: border-box; border-spacing: 2px; border-collapse: separate; text-indent: 0 }
caption { display: table-caption; text-align: -webkit-center }
colgroup { display: table-column-group }
col { display: table-column }
thead { display: table-header-group }
tbody { display: table-row-group }
tfoot { display: table-footer-group }
tr { display: table-row }
td, th { display: table-cell; padding: 1px }
th { font-weight: bold; text-align: -internal-center }
thead, tbody, tfoot, table > tr { vertical-align: middle }
tr, td, th { vertical-align: inherit }
thead, tbody, tfoot, tr { border-color: inherit }
table, caption, colgroup, col, thead, tbody, tfoot, tr, td, th { unicode-bidi: isolate }
input, select, button, textarea { display: inline-block; text-indent: 0; letter-spacing: normal; word-spacing: normal }
input[type=checkbox], input[type=radio] { margin: 3px 3px 3px 4px; padding: 0; width: 13px; height: 13px; box-sizing: border-box }
input[type=radio] { margin: 3px 3px 0 5px }
input[type=hidden] { display: none }
hr { color: gray; border-style: inset; border-width: 1px; margin: 0.5em auto; overflow: hidden }
fieldset { margin-inline: 2px; border: 2px groove; padding: 0.35em 0.75em 0.625em }
legend { padding-inline: 2px }
img { overflow: clip }
:where(details > summary:first-of-type) { display: list-item; list-style: disclosure-closed inside }
details[open] > summary:first-of-type { list-style-type: disclosure-open }
iframe { border: 2px inset }
video { object-fit: contain }
]]

-- Added to STYLE_SHEET in quirks mode. "__qem" marks a margin that is ignored at the edge of <body> or of a table cell (the HTML standard's
-- "margin collapsing quirks").
M.QUIRKS_STYLE_SHEET = [[
blockquote, dir, dl, listing, menu, ol, p, plaintext, pre, ul, xmp, h3 { margin-top: 1__qem; margin-bottom: 1__qem }
h1 { margin-top: 0.67__qem; margin-bottom: 0.67__qem }
h2 { margin-top: 0.83__qem; margin-bottom: 0.83__qem }
h4 { margin-top: 1.33__qem; margin-bottom: 1.33__qem }
h5 { margin-top: 1.67__qem; margin-bottom: 1.67__qem }
h6 { margin-top: 2.33__qem; margin-bottom: 2.33__qem }
table { color: -internal-quirk-inherit; font-weight: normal; font-style: normal; font-size: medium; line-height: normal; white-space: normal; text-align: start }
li { list-style-position: inside }
li :is(dir, menu, ol, ul) { list-style-position: outside }
:is(dir, menu, ol, ul) :is(dir, menu, ol, ul, li) { list-style-position: unset }
]]

-- The HTML standard's "rules for parsing dimension values" and "nonzero dimension values": anything after the digits is ignored.
local function parse_dimension(text, must_be_nonzero)
	--: is(text, Optional(String)); is(must_be_nonzero, Boolean)
	--: returns(Optional(String))
	if not text then return nil end
	local digits, next_character = text:match("^[ \t\r\n\f]*%+?(%d+%.?%d*)(.?)")
	if type(digits) ~= "string" or type(next_character) ~= "string" then return nil end
	local value = tonumber(digits) or 0
	if must_be_nonzero and value == 0 then return nil end
	return ("%g"):format(value) .. (next_character == "%" and "%" or "px")
end
local function parse_pixel_length(text)
	--: is(text, Optional(String))
	--: returns(Optional(String))
	if not text then return nil end
	local digits = text:match("^[ \t\r\n\f]*%+?(%d+)")
	return type(digits) == "string" and digits .. "px" or nil
end
local function parse_color(text)
	--: is(text, Optional(String))
	--: returns(Optional(String))
	local argb = text and values.parse_legacy_color(text)
	return argb and ("#%06x"):format(argb % 0x1000000) or nil
end
local function quote_css_string(text)
	--: is(text, String)
	--: returns(String)
	return '"' .. text:gsub('[\\"\n]', { ["\\"] = "\\\\", ['"'] = '\\"', ["\n"] = "\\a " }) .. '"'
end

local TEXT_ALIGN_BY_ALIGN_ATTRIBUTE = { left = "-webkit-left", right = "-webkit-right", center = "-webkit-center", middle = "-webkit-center", justify = "justify" }
--: is(TEXT_ALIGN_BY_ALIGN_ATTRIBUTE, Map(String, String))
local FONT_SIZE_KEYWORDS = { "x-small", "small", "medium", "large", "x-large", "xx-large", "xxx-large" }
--: is(FONT_SIZE_KEYWORDS, List(String))
local LIST_STYLE_BY_TYPE_ATTRIBUTE = { ["1"] = "decimal", a = "lower-alpha", A = "upper-alpha", i = "lower-roman", I = "upper-roman" }
--: is(LIST_STYLE_BY_TYPE_ATTRIBUTE, Map(String, String))

local function find_table_of_cell(element)
	--: is(element, Element)
	--: returns(Optional(Element))
	local ancestor = element.parent
	while ancestor and ancestor.name ~= "table" do
		if ancestor.name ~= "tr" and ancestor.name ~= "tbody" and ancestor.name ~= "thead" and ancestor.name ~= "tfoot" then return nil end
		ancestor = ancestor.parent
	end
	return ancestor
end

local function is_text_right_to_left(text)
	--: is(text, String)
	--: returns(Optional(Boolean))
	for _, code_point in ipairs(utf8.decode_lossy(text)) do
		local bidi_class = bidi.get_bidi_class(code_point)
		if bidi_class == bidi.bidi_class_numbers.L then return false elseif bidi_class == bidi.bidi_class_numbers.R or bidi_class == bidi.bidi_class_numbers.AL then return true end
	end
	return nil
end

-- Returns the direction for dir="auto", by the first character with a strong direction, or nil if there is none. Elements with their own
-- `dir` don't count.
local function is_content_right_to_left(element)
	--: is(element, Element)
	--: returns(Optional(Boolean))
	for _, node in ipairs(element.child_nodes) do
		local is_right_to_left = nil
		--: is(is_right_to_left, Optional(Boolean))
		if node.discriminator == "text" then is_right_to_left = is_text_right_to_left(node.text)
		elseif node.name ~= "bdi" and node.name ~= "script" and node.name ~= "style" and node.name ~= "textarea" and not node.attributes.dir then is_right_to_left = is_content_right_to_left(node) end
		if is_right_to_left ~= nil then return is_right_to_left end
	end
	return nil
end

-- Returns what the element's legacy attributes say as CSS declarations, or "". They have lower priority than any author style sheet.
function M.get_presentational_hints(element)
	--: is(element, Element)
	--: returns(String)
	if element.element_namespace ~= "html" then return "" end
	local attributes, name, declarations = element.attributes, element.name, {}
	--: is(declarations, List(String))
	local function add_declaration(property, value)
		--: is(property, String); is(value, Optional(String))
		--: returns()
		if value then declarations[#declarations + 1] = property .. ":" .. value end
	end
	local align, valign = attributes.align and attributes.align:lower(), attributes.valign and attributes.valign:lower()
	local dir = attributes.dir and attributes.dir:lower()
	if dir == "auto" or name == "bdi" and dir ~= "ltr" and dir ~= "rtl" then
		if is_content_right_to_left(element) then add_declaration("direction", "rtl") else add_declaration("direction", "ltr") end
		add_declaration("unicode-bidi", (name == "pre" or name == "textarea") and "plaintext" or "isolate")
	end
	if name == "body" then
		add_declaration("background-color", parse_color(attributes.bgcolor))
		add_declaration("color", parse_color(attributes.text))
		for _, side in ipairs({ "top", "bottom" }) do add_declaration("margin-" .. side, parse_pixel_length(attributes.marginheight or attributes.topmargin)) end
		for _, side in ipairs({ "left", "right" }) do add_declaration("margin-" .. side, parse_pixel_length(attributes.marginwidth or attributes.leftmargin)) end
	elseif name == "a" and attributes.href then
		-- The `link` attribute of <body> sets the color of links.
		local ancestor = element.parent
		while ancestor and ancestor.name ~= "body" do ancestor = ancestor.parent end
		if ancestor and ancestor.attributes.link then add_declaration("color", parse_color(ancestor.attributes.link)) end
	elseif name == "table" then
		if align == "left" or align == "right" then add_declaration("float", align) elseif align == "center" then add_declaration("margin-inline", "auto") end
		add_declaration("background-color", parse_color(attributes.bgcolor))
		add_declaration("border-color", parse_color(attributes.bordercolor))
		add_declaration("width", parse_dimension(attributes.width, true))
		add_declaration("height", parse_dimension(attributes.height, false))
		add_declaration("border-spacing", parse_pixel_length(attributes.cellspacing))
		if attributes.border then
			local width = parse_pixel_length(attributes.border) or "1px"
			if width:find("[1-9]") then
				add_declaration("border-width", width)
				add_declaration("border-style", attributes.bordercolor and "solid" or "outset")
			end
		end
	elseif name == "td" or name == "th" or name == "tr" or name == "thead" or name == "tbody" or name == "tfoot" then
		add_declaration("background-color", parse_color(attributes.bgcolor))
		add_declaration("text-align", align and TEXT_ALIGN_BY_ALIGN_ATTRIBUTE[align])
		if valign == "top" or valign == "middle" or valign == "bottom" or valign == "baseline" then add_declaration("vertical-align", valign) end
		add_declaration("height", parse_dimension(attributes.height, name == "td" or name == "th"))
		if name == "td" or name == "th" then
			add_declaration("width", parse_dimension(attributes.width, true))
			if attributes.nowrap then add_declaration("white-space", "nowrap") end
			local table_element = find_table_of_cell(element)
			if table_element then
				add_declaration("padding", parse_pixel_length(table_element.attributes.cellpadding))
				local border = table_element.attributes.border
				if border and (parse_pixel_length(border) or "1px"):find("[1-9]") then
					add_declaration("border-width", "1px")
					add_declaration("border-style", table_element.attributes.bordercolor and "solid" or "inset")
					add_declaration("border-color", parse_color(table_element.attributes.bordercolor))
				end
			end
		end
	elseif name == "col" or name == "colgroup" then add_declaration("width", parse_dimension(attributes.width, false))
	elseif name == "caption" then
		if align == "bottom" then add_declaration("caption-side", "bottom") elseif align == "top" then add_declaration("caption-side", "top") else add_declaration("text-align", align and TEXT_ALIGN_BY_ALIGN_ATTRIBUTE[align]) end
	elseif name == "div" or name == "p" or name == "h1" or name == "h2" or name == "h3" or name == "h4" or name == "h5" or name == "h6" then
		-- `align` on a heading doesn't align the blocks in it, unlike on <div> and <p>.
		if name == "div" or name == "p" then add_declaration("text-align", align and TEXT_ALIGN_BY_ALIGN_ATTRIBUTE[align]) elseif align and TEXT_ALIGN_BY_ALIGN_ATTRIBUTE[align] then add_declaration("text-align", align == "middle" and "center" or align) end
	elseif name == "img" or name == "iframe" or name == "embed" or name == "object" or name == "video" or name == "canvas" or name == "input" and attributes.type == "image" then
		add_declaration("width", parse_dimension(attributes.width, false))
		add_declaration("height", parse_dimension(attributes.height, false))
		if name ~= "video" and name ~= "canvas" then
			local horizontal_margin, vertical_margin = parse_dimension(attributes.hspace, false), parse_dimension(attributes.vspace, false)
			for _, side in ipairs({ "left", "right" }) do add_declaration("margin-" .. side, horizontal_margin) end
			for _, side in ipairs({ "top", "bottom" }) do add_declaration("margin-" .. side, vertical_margin) end
			if align == "left" or align == "right" then 
				add_declaration("float", align)
				add_declaration("vertical-align", "top")
			elseif align == "top" then add_declaration("vertical-align", "top")
			elseif align == "middle" or align == "center" or align == "absmiddle" or align == "abscenter" then add_declaration("vertical-align", "middle")
			elseif align == "texttop" then add_declaration("vertical-align", "text-top")
			elseif align == "bottom" or align == "baseline" or align == "absbottom" then add_declaration("vertical-align", align == "absbottom" and "bottom" or "baseline") end
			local border = parse_pixel_length(attributes.border)
			if border and border:find("[1-9]") then
				add_declaration("border-width", border)
				add_declaration("border-style", "solid")
			end
		end
	elseif name == "hr" then
		if align == "left" then add_declaration("margin", "0.5em auto 0.5em 0") elseif align == "right" then add_declaration("margin", "0.5em 0 0.5em auto") elseif align == "center" then add_declaration("margin-inline", "auto") end
		add_declaration("width", parse_dimension(attributes.width, false))
		local line_color = parse_color(attributes.color) or attributes.noshade and "#808080" or nil
		add_declaration("border-color", line_color)
		add_declaration("background-color", line_color)
		if attributes.color or attributes.noshade then add_declaration("border-style", "solid") end
		local size = tonumber(((attributes.size or ""):match("^%s*(%d+)")))
		if size then
			if size <= 1 then add_declaration("border-bottom-width", "0") else add_declaration("height", ("%dpx"):format(size - 2)) end
		end
	elseif name == "font" then
		add_declaration("color", parse_color(attributes.color))
		if attributes.face then
			local font_families = {}
			--: is(font_families, List(String))
			for family_text in attributes.face:gmatch("[^,]+") do
				local family = family_text:match("^%s*(.-)%s*$") or ""
				family = family:gsub("^['\"](.*)['\"]$", "%1")
				font_families[#font_families + 1] = (family:find("^%l[%l%-]*$") or family:lower() == "monospace") and family or quote_css_string(family)
			end
			add_declaration("font-family", table.concat(font_families, ","))
		end
		local sign, digits = (attributes.size or ""):match("^%s*([+-]?)(%d+)")
		if type(sign) == "string" and type(digits) == "string" then
			local size = tonumber(digits) or 3
			if sign == "+" then size = 3 + size elseif sign == "-" then size = 3 - size end
			add_declaration("font-size", FONT_SIZE_KEYWORDS[math.max(1, math.min(size, 7))])
		end
	elseif name == "br" then
		local clear = attributes.clear and attributes.clear:lower()
		if clear == "left" or clear == "right" then add_declaration("clear", clear) elseif clear == "all" or clear == "both" then add_declaration("clear", "both") end
	elseif name == "ol" or name == "li" or name == "ul" then
		local marker_type = attributes.type
		if marker_type then
			if name ~= "ul" and LIST_STYLE_BY_TYPE_ATTRIBUTE[marker_type] then add_declaration("list-style-type", LIST_STYLE_BY_TYPE_ATTRIBUTE[marker_type])
			elseif name ~= "ol" then
				marker_type = marker_type:lower()
				if marker_type == "disc" or marker_type == "circle" or marker_type == "square" or marker_type == "none" then add_declaration("list-style-type", marker_type) end
			end
		end
	elseif name == "pre" and attributes.wrap then add_declaration("white-space", "pre-wrap") end
	if attributes.background and (name == "body" or name == "table" or name == "td" or name == "th" or name == "tr" or name == "thead" or name == "tbody" or name == "tfoot") and attributes.background ~= "" then
		add_declaration("background-image", "url(" .. quote_css_string(attributes.background) .. ")")
	end
	return table.concat(declarations, ";")
end

M.is_content_right_to_left = is_content_right_to_left

return M
