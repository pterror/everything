-- Parses HTML into the tree of net.xml, to extract data, links and forms from it. Other files use these functions through pages.html.
-- Error handling is simpler than in the HTML standard: Elements that are closed in the wrong order or that aren't allowed at their place,
-- such as text between table rows, stay where the source has them. pages.html_tree follows the standard.
local xml = require("net.xml")
local html_tokenizer = require("pages.html_tokenizer")

local M = {}

--: local Element = xml.XmlElement

local function create_name_set(words)
	--: is(words, String)
	--: returns(Set(String))
	local names = {}
	--: is(names, Set(String))
	for word in words:gmatch("%S+") do names[word] = true end
	return names
end
local VOID_ELEMENTS = create_name_set("area base br col embed hr img input link meta param source track wbr")
local RAW_TEXT_ELEMENTS = create_name_set("script style")
local ESCAPABLE_RAW_TEXT_ELEMENTS = create_name_set("textarea title")
local BLOCK_ELEMENTS = create_name_set("address article aside blockquote body br caption center dd details dialog dir div dl dt fieldset figcaption figure footer form h1 h2 h3 h4 h5 h6 head header hr html legend li main menu nav ol option optgroup p pre search section select summary table tbody tfoot thead title tr ul")
local HIDDEN_ELEMENTS = create_name_set("script style template noscript head title datalist")
-- A start tag closes the last open element of CLOSED_ELEMENTS_BY_START_TAG and everything in it, unless one of
-- SCOPE_BOUNDARIES_BY_START_TAG was opened after it.
local P_CLOSING_ELEMENTS = create_name_set("address article aside blockquote center details dialog dir div dl fieldset figcaption figure footer form h1 h2 h3 h4 h5 h6 header hr main menu nav ol p pre search section table ul")
local CLOSED_ELEMENTS_BY_START_TAG = { li = create_name_set("li"), dt = create_name_set("dt dd"), dd = create_name_set("dt dd"), option = create_name_set("option"), optgroup = create_name_set("option optgroup"), tr = create_name_set("tr td th"), td = create_name_set("td th"), th = create_name_set("td th"), tbody = create_name_set("tr td th thead tbody tfoot"), tfoot = create_name_set("tr td th thead tbody"),
	body = create_name_set("head"), rt = create_name_set("rt rp"), rp = create_name_set("rt rp") }
--: is(CLOSED_ELEMENTS_BY_START_TAG, Map(String, Set(String)))
local SCOPE_BOUNDARIES_BY_START_TAG = { li = create_name_set("ul ol menu"), dt = create_name_set("dl"), dd = create_name_set("dl"), option = create_name_set("select datalist"), optgroup = create_name_set("select"), tr = create_name_set("table"), td = create_name_set("table"), th = create_name_set("table"), tbody = create_name_set("table"), tfoot = create_name_set("table"), body = create_name_set("body"), rt = create_name_set("ruby"), rp = create_name_set("ruby") }
--: is(SCOPE_BOUNDARIES_BY_START_TAG, Map(String, Set(String)))
local P_SCOPE_BOUNDARIES = create_name_set("button table td th caption li object marquee template div section article body")
-- Elements that would be nested deeper become siblings.
local MAX_DEPTH = 512
local function character_from_number(number)
	--: is(number, Number)
	--: returns(String)
	local code_point = html_tokenizer.CODE_POINTS_BY_C1_CONTROL[number] or number
	if code_point == 0 or code_point > 0x10FFFF or code_point >= 0xD800 and code_point < 0xE000 then code_point = 0xFFFD end
	if code_point < 128 then return string.char(code_point) end
	if code_point < 2048 then return string.char(192 + math.floor(code_point / 64), 128 + code_point % 64) end
	if code_point < 65536 then return string.char(224 + math.floor(code_point / 4096), 128 + math.floor(code_point / 64) % 64, 128 + code_point % 64) end
	return string.char(240 + math.floor(code_point / 262144), 128 + math.floor(code_point / 4096) % 64, 128 + math.floor(code_point / 64) % 64, 128 + code_point % 64)
end

-- Returns a function that parses HTML in UTF-8. Its result is an element without a name that contains the outermost elements.
-- Names of elements and attributes are lowercase, and all namespaces are "".
-- character_reference_list: The content of data/net/html-entities.txt.
function M.create_parser(character_reference_list)
	--: is(character_reference_list, String)
	--: returns(Function({ String }, { Element }))
	local characters, names_without_semicolon = {}, {}
	--: is(characters, Map(String, String)); is(names_without_semicolon, Set(String))
	for name, semicolon_marker, code_points in character_reference_list:gmatch("\n(%w+)(%*?) ([%d ]+)") do
		local text = ""
		for code_point_text in code_points:gmatch("%d+") do text = text .. character_from_number(tonumber(code_point_text) or 0) end
		characters[name] = text
		if semicolon_marker == "*" then names_without_semicolon[name] = true end
	end
	local function decode_character_references(text, is_attribute)
		--: is(text, String)
		--: is(is_attribute, Boolean)
		--: returns(String)
		if not text:find("&", 1, true) then return text end
		return (text:gsub("&(#?%w+)(;?)(=?)", function(name, semicolon, equals_sign)
			--: is(name, String); is(semicolon, String); is(equals_sign, String)
			local digits = name:match("^#(%d+)")
			local hex_digits = name:match("^#[xX](%x+)")
			if hex_digits or digits then return character_from_number(hex_digits and tonumber(hex_digits:sub(1, 8), 16) or tonumber((digits or "0"):sub(1, 9)) or 0) .. equals_sign end
			local characters_of_name = characters[name]
			if characters_of_name and (semicolon == ";" or names_without_semicolon[name] and not (is_attribute and equals_sign == "=")) then return characters_of_name .. equals_sign end
			-- In "&copy2026", the longest reference that is valid without a semicolon counts.
			if not is_attribute then
				for prefix_length = math.min(#name, 6), 2, -1 do
					local prefix = name:sub(1, prefix_length)
					local prefix_characters = names_without_semicolon[prefix] and characters[prefix]
					if prefix_characters then return prefix_characters .. name:sub(prefix_length + 1) .. semicolon .. equals_sign end
				end
			end
			return "&" .. name .. semicolon .. equals_sign
		end))
	end

	return function(text)
		--: is(text, String)
		local root = xml.create_element("", "")
		local open_elements, position = { root }, 1
		--: is(open_elements, List(Element))
		local function get_current_element()
			--: returns(Element)
			return open_elements[#open_elements] or root
		end
		local function add_text(content)
			--: is(content, String)
			--: returns()
			if content == "" then return end
			local nodes = get_current_element().nodes
			nodes[#nodes + 1] = { discriminator = "text", text = content }
		end
		local function pop_elements_from(first_index) for i = #open_elements, first_index, -1 do open_elements[i] = nil end end
		local function close_implicitly(closed_names, boundary_names)
			--: is(closed_names, Set(String))
			--: is(boundary_names, Set(String))
			--: returns()
			for i = #open_elements, 2, -1 do
				local element = open_elements[i]
				if not element or boundary_names[element.name] then return end
				if closed_names[element.name] then return pop_elements_from(i) end
			end
		end
		local P_ELEMENTS = create_name_set("p")
		local lowercase_text = nil
		--: is(lowercase_text, Optional(String))
		while true do
			local tag_position = text:find("<", position, true)
			if not tag_position then break end
			add_text(decode_character_references(text:sub(position, tag_position - 1), false))
			if text:find("^<!%-%-", tag_position) then
				local _, end_position = text:find("%-%-!?>", tag_position + 4)
				if text:find("^<!%-%-%-?>", tag_position) then _, end_position = text:find(">", tag_position, true) end
				position = (end_position or #text) + 1
			elseif text:find("^<[!?]", tag_position) or text:find("^</[^%a]", tag_position) then position = (text:find(">", tag_position, true) or #text) + 1
			elseif text:find("^</%a", tag_position) then
				local name, end_position = text:match("^</([^%s/>]+)[^>]*>?()", tag_position)
				position = end_position or #text + 1
				local lowercase_name = (name or ""):lower()
				if lowercase_name == "br" then
					local nodes = get_current_element().nodes
					nodes[#nodes + 1] = { discriminator = "element", element = xml.create_element("br", "") }
				end
				for i = #open_elements, 2, -1 do
					local open_element = open_elements[i]
					if open_element and open_element.name == lowercase_name then
						pop_elements_from(i)
						break
					end
					-- An end tag can't close elements outside of the current table.
					if open_element and open_element.name == "table" and lowercase_name ~= "body" and lowercase_name ~= "html" then break end
				end
			elseif text:find("^<%a", tag_position) then
				local name, name_end = text:match("^<([^%s/>]+)()", tag_position)
				local element, is_complete = xml.create_element((name or ""):lower(), ""), false
				position = name_end or #text + 1
				while true do
					position = text:match("^[%s/]*()", position) or position
					if position > #text then break end
					if text:sub(position, position) == ">" then
						position, is_complete = position + 1, true
						break
					end
					local attribute_name, attribute_name_end = text:match("^(=?[^%s/>=]*)()", position)
					if not attribute_name or not attribute_name_end or attribute_name_end == position then
						position = position + 1
						continue
					end
					position = attribute_name_end
					local value = ""
					local value_start = text:match("^%s*=%s*()", position)
					if value_start then
						local quote = text:sub(value_start, value_start)
						if quote == '"' or quote == "'" then
							local value_end = text:find(quote, value_start + 1, true) or #text + 1
							value, position = text:sub(value_start + 1, value_end - 1), value_end + 1
						else
							local word, value_end = text:match("^([^%s>]*)()", value_start)
							value, position = word or "", value_end or #text + 1
						end
					end
					local lowercase_name = attribute_name:lower()
					if element.attributes[lowercase_name] == nil then element.attributes[lowercase_name] = decode_character_references(value, true) end
				end
				-- A tag that never ends is ignored.
				if not is_complete then break end
				local element_name = element.name
				if P_CLOSING_ELEMENTS[element_name] then close_implicitly(P_ELEMENTS, P_SCOPE_BOUNDARIES) end
				local closed_names = CLOSED_ELEMENTS_BY_START_TAG[element_name]
				if closed_names then close_implicitly(closed_names, SCOPE_BOUNDARIES_BY_START_TAG[element_name] or P_SCOPE_BOUNDARIES) end
				-- A page has only one <html> and one <body>.
				if (element_name == "html" or element_name == "body") and #open_elements > 1 then
					local is_already_open = false
					for _, open_element in ipairs(open_elements) do is_already_open = is_already_open or open_element.name == element_name end
					if is_already_open then continue end
				end
				local nodes = get_current_element().nodes
				nodes[#nodes + 1] = { discriminator = "element", element = element }
				if RAW_TEXT_ELEMENTS[element_name] or ESCAPABLE_RAW_TEXT_ELEMENTS[element_name] then
					-- `lower` only changes ASCII letters, so positions are the same in both texts.
					local lowercase_source = lowercase_text or text:lower()
					lowercase_text = lowercase_source
					local end_tag_position, end_tag_name_end = lowercase_source:find("</" .. element_name .. "[%s/>]", position)
					local content = text:sub(position, (end_tag_position or #text + 1) - 1)
					if content ~= "" then element.nodes[1] = { discriminator = "text", text = RAW_TEXT_ELEMENTS[element_name] and content or decode_character_references((content:gsub("^\r?\n", "")), false) } end
					position = end_tag_name_end and (text:find(">", end_tag_name_end, true) or #text) + 1 or #text + 1
				elseif not VOID_ELEMENTS[element_name] and #open_elements < MAX_DEPTH then open_elements[#open_elements + 1] = element end
			else
				add_text("<")
				position = tag_position + 1
			end
		end
		if position <= #text then add_text(decode_character_references(text:sub(position), false)) end
		return root
	end
end

-- Calls `visit` for each descendant in document order. If it returns true, the descendants of that element are skipped.
function M.visit_descendant_elements(element, visit)
	--: is(element, Element)
	--: is(visit, Function({ Element }, { Optional(Boolean) }))
	--: returns()
	for _, node in ipairs(element.nodes) do
		if node.discriminator == "text" then continue end
		if not visit(node.element) then M.visit_descendant_elements(node.element, visit) end
	end
end

-- Returns the text that a reader sees: block elements are on their own lines, and scripts, styles and hidden elements are omitted.
function M.get_visible_text(element)
	--: is(element, Element)
	--: returns(String)
	local parts = {}
	--: is(parts, List(String))
	local function add_visible_text(parent, is_preformatted)
		--: is(parent, Element)
		--: is(is_preformatted, Boolean)
		--: returns()
		for _, node in ipairs(parent.nodes) do
			if node.discriminator == "text" then
				-- Until the end, \1 stands for a line break and \2 for a space that isn't collapsed.
				parts[#parts + 1] = is_preformatted and node.text:gsub("\r?\n", "\1"):gsub("[ \t]", { [" "] = "\2", ["\t"] = "\2\2\2\2" }) or node.text:gsub("[ \t\r\n\f]+", " ")
			else
				local child = node.element
				local style = (child.attributes.style or ""):gsub("%s", ""):lower()
				if HIDDEN_ELEMENTS[child.name] or child.attributes.hidden or style:find("display:none", 1, true) then continue end
				local is_block = BLOCK_ELEMENTS[child.name]
				if is_block then parts[#parts + 1] = "\1" elseif child.name == "td" or child.name == "th" then parts[#parts + 1] = "\t" end
				if child.name == "img" then parts[#parts + 1] = child.attributes.alt or "" end
				add_visible_text(child, is_preformatted or child.name == "pre" or child.name == "textarea")
				if is_block then parts[#parts + 1] = "\1" end
			end
		end
	end
	add_visible_text(element, element.name == "pre")
	return (table.concat(parts):gsub("[ \t]*\1[ \t]*", "\1"):gsub("\1+", "\n"):gsub(" *\t *", "\t"):gsub("  +", " "):gsub("^%s+", ""):gsub("%s+$", ""):gsub("\2", " "))
end

return M
