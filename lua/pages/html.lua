-- Parses, serializes and sanitizes HTML, after the WHATWG standard (https://html.spec.whatwg.org/multipage/parsing.html).
-- TODO: Use one parser. Feeds, app stores and pages.page_content need the tree of net.xml, which only pages.html_to_xml_tree makes.
local html_tree = require("pages.html_tree")
local charsets = require("pages.charsets")
local encodings = require("unicode.encodings")
local html_to_xml_tree = require("pages.html_to_xml_tree")
local html_tokenizer = require("pages.html_tokenizer")
local tree = require("pages.dom_tree")
local utf8 = require("unicode.utf8")

local M = {}

M.parse_page, M.parse_fragment = html_tree.parse_page, html_tree.parse_fragment

-- Encodings: https://encoding.spec.whatwg.org/

local REPLACEMENT_CHARACTER = "\239\191\189"

local function replace_invalid_utf8(bytes)
	--: is(bytes, String)
	--: returns(String)
	local position = bytes:find("[\128-\255]")
	if not position then return bytes end
	local parts, start_position = {}, 1
	--: is(parts, List(String))
	while position do
		-- The position is that of a byte that isn't ASCII, so the count is 0 only for a byte that begins no sequence.
		local sequence_length, min_byte, max_byte = utf8.get_utf8_sequence_length_and_second_byte_range(bytes:byte(position) or 0)
		local continuation_count = (sequence_length or 1) - 1
		local valid_byte_count = 1
		while valid_byte_count <= continuation_count do
			local next_byte = bytes:byte(position + valid_byte_count)
			if not next_byte or next_byte < min_byte or next_byte > max_byte then break end
			min_byte, max_byte, valid_byte_count = 0x80, 0xBF, valid_byte_count + 1
		end
		if continuation_count == 0 or valid_byte_count <= continuation_count then
			parts[#parts + 1] = bytes:sub(start_position, position - 1)
			parts[#parts + 1] = REPLACEMENT_CHARACTER
			start_position = position + valid_byte_count
		end
		position = bytes:find("[\128-\255]", position + valid_byte_count)
	end
	if start_position == 1 then return bytes end
	parts[#parts + 1] = bytes:sub(start_position)
	return table.concat(parts)
end

local function utf8_from_utf16(bytes, is_big_endian)
	--: is(bytes, String); is(is_big_endian, Boolean)
	--: returns(String)
	local parts, high_surrogate = {}, nil
	--: is(parts, List(String)); is(high_surrogate, Optional(Number))
	for i = 1, #bytes - 1, 2 do
		local first_byte, second_byte = bytes:byte(i, i + 1)
		local code_unit = is_big_endian and (first_byte or 0) * 256 + (second_byte or 0) or (second_byte or 0) * 256 + (first_byte or 0)
		if high_surrogate and code_unit >= 0xDC00 and code_unit < 0xE000 then
			parts[#parts + 1] = utf8.encode_code_point(0x10000 + (high_surrogate - 0xD800) * 1024 + code_unit - 0xDC00)
			high_surrogate = nil
		else
			if high_surrogate then parts[#parts + 1] = REPLACEMENT_CHARACTER end
			high_surrogate = nil
			if code_unit >= 0xD800 and code_unit < 0xDC00 then high_surrogate = code_unit
			elseif code_unit >= 0xDC00 and code_unit < 0xE000 then parts[#parts + 1] = REPLACEMENT_CHARACTER
			else parts[#parts + 1] = utf8.encode_code_point(code_unit) end
		end
	end
	if high_surrogate or #bytes % 2 == 1 then parts[#parts + 1] = REPLACEMENT_CHARACTER end
	return table.concat(parts)
end

local function utf8_from_single_byte_encoding(bytes, characters)
	--: is(bytes, String); is(characters, String)
	--: returns(String)
	local characters_by_byte, byte = {}, 128
	--: is(characters_by_byte, Map(String, String))
	for character in characters:gmatch("[^\128-\191][\128-\191]*") do
		characters_by_byte[string.char(byte)] = character
		byte = byte + 1
	end
	return (bytes:gsub("[\128-\255]", characters_by_byte))
end

local MULTIBYTE_ENCODINGS = { shift_jis = true, ["euc-jp"] = true, gb18030 = true, big5 = true, ["euc-kr"] = true } --: is(MULTIBYTE_ENCODINGS, Set(String))

local function find_encoding_by_label(label)
	--: is(label, String)
	--: returns(Optional(String))
	return charsets.encoding_names_by_label[(label:gsub("^[\t\n\f\r ]+", ""):gsub("[\t\n\f\r ]+$", "")):lower()]
end

-- Finds the encoding label in "text/html; charset=…":
-- https://html.spec.whatwg.org/multipage/urls-and-fetching.html#extracting-character-encodings-from-meta-elements
local function extract_label_from_content_type(content)
	--: is(content, String)
	--: returns(Optional(String))
	local position = 1
	local lowercase_content = content:lower()
	while true do
		local _, keyword_end = lowercase_content:find("charset", position, true)
		if not keyword_end then return nil end
		local value = content:match("^[\t\n\f\r ]*=[\t\n\f\r ]*(.*)", keyword_end + 1)
		if value then
			if value:find('^"') then return value:match('^"([^"]*)"') end
			if value:find("^'") then return value:match("^'([^']*)'") end
			return value:match("^[^\t\n\f\r ;]*")
		end
		position = keyword_end + 1
	end
end

-- Finds the encoding label that the first 1024 bytes of a page declare:
-- https://html.spec.whatwg.org/multipage/parsing.html#prescan-a-byte-stream-to-determine-its-encoding
local function prescan_encoding_label(bytes)
	--: is(bytes, String)
	--: returns(Optional(String))
	local prescanned_bytes = bytes:sub(1, 1024)
	if prescanned_bytes:sub(1, 6) == "<\0?\0x\0" then return "utf-16le" elseif prescanned_bytes:sub(1, 6) == "\0<\0?\0x" then return "utf-16be" end
	local tokenizer = html_tokenizer.create_tokenizer(prescanned_bytes)
	while true do
		local token_type = tokenizer:read_next_token()
		if token_type == "end_of_file" then return nil end
		if token_type == "start_tag" and tokenizer.name == "meta" then
			local label = tokenizer.attributes.charset
			local content = tokenizer.attributes.content
			if not label and content and (tokenizer.attributes["http-equiv"] or ""):lower() == "content-type" then label = extract_label_from_content_type(content) end
			if label and find_encoding_by_label(label) then return label end
		end
	end
end

-- Decodes a page to UTF-8. The encoding is taken from the byte order mark, `declared_label` or the page's <meta>, in this order, and is
-- otherwise Windows-1252. Returns nil and an error message if the encoding is unknown or unsupported.
-- declared_label: The charset that the sender declared, such as in the Content-Type header.
function M.decode_to_utf8(bytes, declared_label)
	--: is(bytes, String); is(declared_label, Optional(String))
	--: returns(Optional(String), Optional(String))
	if bytes:sub(1, 3) == "\239\187\191" then return replace_invalid_utf8(bytes:sub(4)) end
	if bytes:sub(1, 2) == "\255\254" then return utf8_from_utf16(bytes:sub(3), false) end
	if bytes:sub(1, 2) == "\254\255" then return utf8_from_utf16(bytes:sub(3), true) end
	local encoding = nil
	--: is(encoding, Optional(String))
	if declared_label and declared_label ~= "" then
		encoding = find_encoding_by_label(declared_label)
		if not encoding then return nil, "Unknown character encoding “" .. declared_label .. "”." end
	else
		encoding = find_encoding_by_label(prescan_encoding_label(bytes) or "windows-1252")
		-- The prescan could read the label as ASCII, so the page isn't in UTF-16.
		if (encoding == "utf-16le" or encoding == "utf-16be") and not bytes:sub(1, 6):find("%z") then encoding = "utf-8" end
		if encoding == "x-user-defined" then encoding = "windows-1252" end
	end
	if encoding == "utf-8" then return replace_invalid_utf8(bytes) end
	if encoding == "utf-16le" or encoding == "utf-16be" then return utf8_from_utf16(bytes, encoding == "utf-16be") end
	local characters = charsets.single_byte_characters[encoding or ""]
	if characters then return utf8_from_single_byte_encoding(bytes, characters) end
	if encoding == "gbk" then encoding = "gb18030" end
	if encoding and MULTIBYTE_ENCODINGS[encoding] then return (encodings.decode_reversibly(bytes, encoding):gsub("\239[\158\159][\128-\191]", REPLACEMENT_CHARACTER)) end
	return nil, "The character encoding " .. (encoding or "") .. " isn't supported."
end

-- Serializing: https://html.spec.whatwg.org/multipage/parsing.html#serialising-html-fragments

local VOID_ELEMENTS = { area = true, base = true, basefont = true, bgsound = true, br = true, col = true, embed = true, frame = true, hr = true, img = true, input = true, keygen = true, link = true,
	meta = true, param = true, source = true, track = true, wbr = true }
--: is(VOID_ELEMENTS, Map(String, Boolean))
-- The text of these elements isn't escaped. <noscript> isn't among them, as in a browser with scripting disabled.
local RAW_TEXT_ELEMENTS = { style = true, script = true, xmp = true, iframe = true, noembed = true, noframes = true, plaintext = true }
--: is(RAW_TEXT_ELEMENTS, Map(String, Boolean))

local ESCAPES = { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;", ['"'] = "&quot;", ["\194\160"] = "&nbsp;" }
--: is(ESCAPES, Map(String, String))

local function escape_text(text)
	--: is(text, String)
	--: returns(String)
	return (text:gsub("[&<>]", ESCAPES):gsub("\194\160", "&nbsp;"))
end

-- Returns the HTML of an element including its own tags, like `outerHTML`. Two differences make the result stable: Attributes are sorted by
-- name, and a line break at the start of <pre>, <listing> and <textarea> is doubled, because parsers drop the first one.
-- pause: called regularly.
function M.serialize(element, pause)
	--: is(element, tree.Element); is(pause, Optional(Function({}, {})))
	--: returns(String)
	local parts = {}
	--: is(parts, List(String))
	-- A stack of nodes and of elements whose end tag is still to be written.
	local pending_nodes, pending_end_tags = { element }, { false }
	--: is(pending_nodes, List(tree.Node)); is(pending_end_tags, List(Boolean))
	while #pending_nodes > 0 do
		local node, is_end_tag = table.remove(pending_nodes), table.remove(pending_end_tags)
		if not node then break end
		if pause then pause() end
		if node.discriminator == "text" then
			local parent = node.parent
			parts[#parts + 1] = parent and parent.element_namespace == "html" and RAW_TEXT_ELEMENTS[parent.name] and node.text or escape_text(node.text)
		elseif is_end_tag then parts[#parts + 1] = "</" .. node.name .. ">"
		else
			local attribute_names = {}
			--: is(attribute_names, List(String))
			for name in pairs(node.attributes) do attribute_names[#attribute_names + 1] = name end
			table.sort(attribute_names)
			parts[#parts + 1] = "<" .. node.name
			for _, name in ipairs(attribute_names) do parts[#parts + 1] = " " .. name .. '="' .. escape_text(node.attributes[name] or ""):gsub('"', "&quot;") .. '"' end
			parts[#parts + 1] = ">"
			local first_child = node.child_nodes[1]
			if node.element_namespace == "html" and (node.name == "pre" or node.name == "listing" or node.name == "textarea") and first_child and first_child.discriminator == "text" and first_child.text:sub(1, 1) == "\n" then parts[#parts + 1] = "\n" end
			if node.element_namespace ~= "html" or not VOID_ELEMENTS[node.name] then
				pending_nodes[#pending_nodes + 1], pending_end_tags[#pending_end_tags + 1] = node, true
				for i = #node.child_nodes, 1, -1 do
					local child_node = node.child_nodes[i]
					if child_node then pending_nodes[#pending_nodes + 1], pending_end_tags[#pending_end_tags + 1] = child_node, false end
				end
			end
		end
	end
	return table.concat(parts)
end

-- These elements are removed with their content. SVG's <set> and <animate> could later set a URL or an event handler attribute that was
-- removed.
local ACTIVE_ELEMENTS = { script = true, base = true, link = true, object = true, embed = true, applet = true, iframe = true, frame = true, portal = true, fencedframe = true,
	template = true, noembed = true, noframes = true, set = true, animate = true, animatemotion = true, animatetransform = true, animatecolor = true, handler = true, listener = true }
--: is(ACTIVE_ELEMENTS, Map(String, Boolean))
-- Attributes that can contain a "javascript:" URL.
local URL_ATTRIBUTES = { href = true, ["xlink:href"] = true, src = true, action = true, formaction = true, data = true, background = true, poster = true, cite = true, longdesc = true, lowsrc = true,
	dynsrc = true, codebase = true, from = true, to = true, values = true, by = true }
--: is(URL_ATTRIBUTES, Map(String, Boolean))
-- "ping" and "attributionsrc" report clicks to a server, "srcdoc" contains a page, and "manifest" is loaded.
local REMOVED_ATTRIBUTES = { srcdoc = true, ping = true, manifest = true, autofocus = true, nonce = true, is = true, attributionsrc = true, ["xml:base"] = true }
--: is(REMOVED_ATTRIBUTES, Map(String, Boolean))

-- Returns whether opening the URL runs a script. Browsers ignore control characters in URLs
-- (https://url.spec.whatwg.org/#concept-basic-url-parser).
local function is_script_url(url)
	--: is(url, String)
	--: returns(Boolean)
	local scheme = url:gsub("[%z\1-\32\127]", ""):lower():match("^([%w+.-]+):")
	return scheme == "javascript" or scheme == "vbscript" or scheme == "livescript"
end

local function sanitize_attributes(element)
	--: is(element, tree.Element)
	--: returns()
	local remaining_attributes = {}
	--: is(remaining_attributes, Map(String, String))
	for name, value in pairs(element.attributes) do
		local lowercase_name = name:lower()
		-- Some parsers resolve namespace prefixes, so "x:href" can mean "xlink:href".
		local local_name = lowercase_name:match("[^:]*$") or lowercase_name
		if lowercase_name:sub(1, 2) ~= "on" and local_name:sub(1, 2) ~= "on" and not REMOVED_ATTRIBUTES[lowercase_name] and not ((URL_ATTRIBUTES[lowercase_name] or URL_ATTRIBUTES[local_name]) and is_script_url(value)) then remaining_attributes[name] = value end
	end
	element.attributes = remaining_attributes
end

local function is_active_element(element)
	--: is(element, tree.Element)
	--: returns(Boolean)
	local name = element.name:lower()
	name = name:match("[^:]*$") or name
	if name ~= "meta" then return ACTIVE_ELEMENTS[name] == true end
	-- Other <meta> elements can redirect to another page or set a content security policy. The serialized page is in UTF-8.
	if not element.attributes.charset then return true end
	element.attributes = { charset = "utf-8" }
	return false
end

-- Serialized <style> elements aren't escaped, so their text must not contain anything that another parser could read as a tag. "\3c " is
-- "<" in CSS.
local function escape_tags_in_style(element)
	--: is(element, tree.Element)
	--: returns()
	for _, node in ipairs(element.child_nodes) do
		if node.discriminator == "text" then node.text = node.text:gsub("<([%a/!?])", "\\3c %1") else continue end
	end
end

-- Changes the page so that it runs no scripts, loads no other pages and doesn't change how URLs are resolved, also if it's serialized and
-- parsed by another engine, with or without scripting. Returns the same page.
-- Images and style sheets keep their URLs, so the caller has to restrict network access.
function M.sanitize_page(page)
	--: is(page, tree.Page)
	--: returns(tree.Page)
	local pending_elements = { page.root }
	--: is(pending_elements, List(tree.Element))
	while #pending_elements > 0 do
		local element = table.remove(pending_elements)
		if not element then break end
		sanitize_attributes(element)
		local remaining_nodes = {}
		--: is(remaining_nodes, List(tree.Node))
		local pending_nodes = {}
		--: is(pending_nodes, List(tree.Node))
		local function add_pending_nodes(nodes)
			--: is(nodes, List(tree.Node))
			--: returns()
			for i = #nodes, 1, -1 do
				local node = nodes[i]
				if node then pending_nodes[#pending_nodes + 1] = node end
			end
		end
		add_pending_nodes(element.child_nodes)
		while #pending_nodes > 0 do
			local node = table.remove(pending_nodes)
			if not node then break end
			node.parent, node.child_index = nil, 0
			if node.discriminator == "text" then remaining_nodes[#remaining_nodes + 1] = node
			elseif node.name:lower() == "noscript" then
				-- With scripting, browsers parse the content of <noscript> as text, so its elements are moved out of it.
				add_pending_nodes(node.child_nodes)
			elseif not is_active_element(node) then
				if node.element_namespace == "html" then
					if node.name == "style" then escape_tags_in_style(node) elseif node.name == "xmp" or node.name == "plaintext" then node.name = "pre" end
				end
				remaining_nodes[#remaining_nodes + 1] = node
				pending_elements[#pending_elements + 1] = node
			else continue end
		end
		element.child_nodes = remaining_nodes
		for i, node in ipairs(remaining_nodes) do node.parent, node.child_index = element, i end
	end
	return page
end

M.create_xml_tree_parser, M.get_visible_text, M.visit_descendant_elements = html_to_xml_tree.create_parser, html_to_xml_tree.get_visible_text, html_to_xml_tree.visit_descendant_elements

return M
