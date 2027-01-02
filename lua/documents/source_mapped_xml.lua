-- Parses XML and HTML into a tree in which each node knows where it is in the source, so that the source can be changed there. For XML that
-- is only read, lua/net/xml.lua is enough.
--
-- HTML is read leniently: end tags can be missing, and invalid markup is no error. Only elements that are nested more than 200 deep are
-- refused. The result can differ from what the HTML standard prescribes for invalid pages, such as for content that is in a table but not
-- in a cell.
local utf8 = require("unicode.utf8")

local M = {}

--: SourceText = { discriminator = "text", start_byte = Number, end_byte = Number }
-- name: Without its prefix, and in lower case for HTML.
-- start_byte, end_byte: The whole element with its tags, from 0. If an element has no end tag, it ends where the next markup implies it.
-- inner_start_byte, inner_end_byte: Its content, without the tags.
-- is_single_tag: Written as one tag, without content.
--: SourceElement = { discriminator = "element", name = String, prefix = String, attributes = Map(String, String), child_nodes = List(SourceNode), start_byte = Number, inner_start_byte = Number, inner_end_byte = Number, end_byte = Number, is_single_tag = Boolean }
--: SourceNode = OneOf(SourceText, SourceElement)

local MAX_DEPTH = 200
-- The words of a text that are separated by spaces, as a set.
function M.create_word_set_from_space_separated_text(words)
	--: is(words, String)
	--: returns(Set(String))
	local word_set = {}
	--: is(word_set, Set(String))
	for word in words:gmatch("%S+") do word_set[word] = true end
	return word_set
end
local set_from_words = M.create_word_set_from_space_separated_text
-- The HTML standard, 13.1.2: elements without content, and those whose content isn't HTML.
local VOID_ELEMENTS = set_from_words("area base br col embed hr img input link meta source track wbr param")
local RAW_TEXT_ELEMENTS = set_from_words("script style textarea title xmp iframe noembed noframes")
-- 13.1.2.4: what ends a paragraph that has no end of its own.
local PARAGRAPH_ENDING_ELEMENTS = set_from_words("address article aside blockquote details dialog div dl fieldset figcaption figure footer form h1 h2 h3 h4 h5 h6 header hgroup hr main menu nav ol p pre search section table ul")
-- What the beginning of one ends of those that are open, up to the one in the second place.
local IMPLIED_END_TAGS = { li = { set_from_words("li p"), set_from_words("ul ol menu") }, dt = { set_from_words("dt dd p"), set_from_words("dl") }, dd = { set_from_words("dt dd p"), set_from_words("dl") }, tr = { set_from_words("tr td th p caption colgroup"), set_from_words("table thead tbody tfoot") }, td = { set_from_words("td th p"), set_from_words("tr table") },
	th = { set_from_words("td th p"), set_from_words("tr table") }, tbody = { set_from_words("thead tbody tfoot tr td th p caption colgroup"), set_from_words("table") }, tfoot = { set_from_words("thead tbody tfoot tr td th p"), set_from_words("table") }, thead = { set_from_words("caption colgroup p"), set_from_words("table") },
	option = { set_from_words("option"), set_from_words("select") } }
--: is(IMPLIED_END_TAGS, Map(String, List(Set(String))))

local CHARACTER_BY_ENTITY_NAME = { amp = "&", lt = "<", gt = ">", quot = '"', apos = "'" }
--: is(CHARACTER_BY_ENTITY_NAME, Map(String, String))
do
	local code_point = 160
	for name in ("nbsp iexcl cent pound curren yen brvbar sect uml copy ordf laquo not shy reg macr deg plusmn sup2 sup3 acute micro para middot cedil sup1 ordm raquo frac14 frac12 frac34 iquest " ..
		"Agrave Aacute Acirc Atilde Auml Aring AElig Ccedil Egrave Eacute Ecirc Euml Igrave Iacute Icirc Iuml ETH Ntilde Ograve Oacute Ocirc Otilde Ouml times Oslash Ugrave Uacute Ucirc Uuml Yacute THORN szlig " ..
		"agrave aacute acirc atilde auml aring aelig ccedil egrave eacute ecirc euml igrave iacute icirc iuml eth ntilde ograve oacute ocirc otilde ouml divide oslash ugrave uacute ucirc uuml yacute thorn yuml"):gmatch("%S+") do
		CHARACTER_BY_ENTITY_NAME[name] = utf8.encode_code_point(code_point)
		code_point = code_point + 1
	end
	for name, decimal_code_point in ("OElig 338 oelig 339 Scaron 352 scaron 353 Yuml 376 fnof 402 circ 710 tilde 732 Alpha 913 Beta 914 Gamma 915 Delta 916 Epsilon 917 Zeta 918 Eta 919 Theta 920 Iota 921 Kappa 922 Lambda 923 Mu 924 Nu 925 Xi 926 Omicron 927 Pi 928 " ..
		"Rho 929 Sigma 931 Tau 932 Upsilon 933 Phi 934 Chi 935 Psi 936 Omega 937 alpha 945 beta 946 gamma 947 delta 948 epsilon 949 zeta 950 eta 951 theta 952 iota 953 kappa 954 lambda 955 mu 956 nu 957 xi 958 omicron 959 pi 960 rho 961 " ..
		"sigmaf 962 sigma 963 tau 964 upsilon 965 phi 966 chi 967 psi 968 omega 969 ensp 8194 emsp 8195 thinsp 8201 zwnj 8204 zwj 8205 lrm 8206 rlm 8207 ndash 8211 mdash 8212 lsquo 8216 rsquo 8217 sbquo 8218 ldquo 8220 rdquo 8221 bdquo 8222 " ..
		"dagger 8224 Dagger 8225 bull 8226 hellip 8230 permil 8240 prime 8242 Prime 8243 lsaquo 8249 rsaquo 8250 oline 8254 euro 8364 trade 8482 larr 8592 uarr 8593 rarr 8594 darr 8595 harr 8596 lArr 8656 rArr 8658 hArr 8660 forall 8704 part 8706 " ..
		"exist 8707 empty 8709 nabla 8711 isin 8712 notin 8713 ni 8715 prod 8719 sum 8721 minus 8722 lowast 8727 radic 8730 prop 8733 infin 8734 ang 8736 and 8743 or 8744 cap 8745 cup 8746 int 8747 there4 8756 sim 8764 cong 8773 asymp 8776 ne 8800 " ..
		"equiv 8801 le 8804 ge 8805 sub 8834 sup 8835 nsub 8836 sube 8838 supe 8839 oplus 8853 otimes 8855 perp 8869 sdot 8901 loz 9674 spades 9824 clubs 9827 hearts 9829 diams 9830"):gmatch("(%a+%d*) (%d+)") do CHARACTER_BY_ENTITY_NAME[name] = utf8.encode_code_point(tonumber(decimal_code_point) or 0) end
end

-- Returns the text for the character reference at a position, and the position after it. Returns nil and the same position if there is
-- none, because then "&" stands for itself.
function M.decode_character_reference(text, position, is_html)
	--: is(text, String); is(position, Number); is(is_html, Boolean)
	--: returns(Optional(String), Number)
	local name, end_position = text:match("^&(#?%w+);()", position)
	if not name or not end_position then return nil, position end
	local named_character = CHARACTER_BY_ENTITY_NAME[name]
	if named_character and (is_html or #named_character == 1) then return named_character, end_position end
	local decimal_digits = name:match("^#(%d+)$")
	local hexadecimal_digits = name:match("^#[xX](%x+)$")
	local code_point = decimal_digits and #decimal_digits < 8 and tonumber(decimal_digits) or hexadecimal_digits and #hexadecimal_digits < 7 and tonumber(hexadecimal_digits, 16) or nil
	if not code_point then return nil, position end
	if code_point == 0 or code_point > 0x10FFFF or code_point >= 0xD800 and code_point <= 0xDFFF then return "\239\191\189", end_position end
	return utf8.encode_code_point(code_point), end_position
end

-- Decodes a part of the source that has no tags. Calls emit_segment(text, start_byte, end_byte, is_exact) for each segment. is_exact: The
-- text has the same bytes as the source.
function M.decode_text_segments(text, start_byte, end_byte, is_html, emit_segment)
	--: is(text, String); is(start_byte, Number); is(end_byte, Number); is(is_html, Boolean); is(emit_segment, Function({ String, Number, Number, Boolean }, {}))
	--: returns()
	local searched_byte, unwritten_byte = start_byte, start_byte
	while searched_byte < end_byte do
		local reference_position = text:find("&", searched_byte + 1, true)
		if not reference_position or reference_position > end_byte then break end
		local decoded_character, end_position = M.decode_character_reference(text, reference_position, is_html)
		if decoded_character then
			if reference_position - 1 > unwritten_byte then emit_segment(text:sub(unwritten_byte + 1, reference_position - 1), unwritten_byte, reference_position - 1, true) end
			emit_segment(decoded_character, reference_position - 1, end_position - 1, false)
			searched_byte, unwritten_byte = end_position - 1, end_position - 1
		else searched_byte = reference_position end
	end
	if end_byte > unwritten_byte then emit_segment(text:sub(unwritten_byte + 1, end_byte), unwritten_byte, end_byte, true) end
end

local function decode_character_references(text, is_html)
	--: is(text, String); is(is_html, Boolean)
	--: returns(String)
	if not text:find("&", 1, true) then return text end
	local segments = {}
	--: is(segments, List(String))
	M.decode_text_segments(text, 0, #text, is_html, function(segment) segments[#segments + 1] = segment end)
	return table.concat(segments)
end

-- The name, the attributes and where it goes on, of a tag that begins at `at` (counted from 1).
-- value_start_byte, value_end_byte: Where the source has the value of the attribute `located_name`, without its quotation marks. nil if the tag doesn't have it.
local function parse_start_tag(text, position, is_html, located_name)
	--: is(text, String); is(position, Number); is(is_html, Boolean); is(located_name, Optional(String))
	local name, next_position = text:match("^<([%a_:][^%s/>]*)()", position)
	if not name or not next_position then return nil end
	local attributes, value_start_byte, value_end_byte = {}, nil, nil
	--: is(attributes, Map(String, String)); is(value_start_byte, Optional(Number)); is(value_end_byte, Optional(Number))
	while true do
		next_position = text:match("^[%s/]*()", next_position) or next_position
		if text:sub(next_position, next_position) == ">" then break end
		local attribute_name, value_end_position = text:match("^([^%s=/>]+)%s*()", next_position)
		if not attribute_name or not value_end_position then return nil end
		if is_html then attribute_name = attribute_name:lower() end
		local value, value_position = "", value_end_position
		if text:sub(value_end_position, value_end_position) == "=" then
			local quote, value_start_position = text:match("^=%s*([\"'])()", value_end_position)
			if quote and value_start_position then
				local closing_quote_position = text:find(quote, value_start_position, true)
				if not closing_quote_position then return nil end
				value, value_position, value_end_position = text:sub(value_start_position, closing_quote_position - 1), value_start_position, closing_quote_position + 1
			else
				local unquoted_value, bare_end_position = text:match("^=%s*([^%s>]*)()", value_end_position)
				value, value_end_position = unquoted_value or "", bare_end_position or value_end_position + 1
				value_position = value_end_position - #value
			end
		end
		if attributes[attribute_name] == nil then
			attributes[attribute_name] = decode_character_references(value, is_html)
			if attribute_name == located_name then value_start_byte, value_end_byte = value_position - 1, value_position - 1 + #value end
		end
		next_position = value_end_position
	end
	return { name = name, attributes = attributes, after = next_position + 1, is_single = text:sub(next_position - 1, next_position - 1) == "/", value_start_byte = value_start_byte, value_end_byte = value_end_byte }
end

-- Returns the first byte of an attribute's value in the source and the one after its last, or nil if the element doesn't have the attribute. name: with its prefix, and in lower case for HTML.
function M.find_attribute_value(text, element, name, is_html)
	--: is(text, String); is(element, SourceElement); is(name, String); is(is_html, Boolean)
	--: returns(Number, Number)
	--: returns(Nil, Nil)
	local start_tag = parse_start_tag(text, element.start_byte + 1, is_html, name)
	local start_byte, end_byte = start_tag and start_tag.value_start_byte, start_tag and start_tag.value_end_byte
	if not start_byte or not end_byte then return nil, nil end
	return start_byte, end_byte
end

local function create_element(name, prefix, attributes, start_byte, inner_start_byte)
	--: is(name, String); is(prefix, String); is(attributes, Map(String, String)); is(start_byte, Number); is(inner_start_byte, Number)
	--: returns(SourceElement)
	return { discriminator = "element", name = name, prefix = prefix, attributes = attributes, child_nodes = {}, start_byte = start_byte, inner_start_byte = inner_start_byte, inner_end_byte = inner_start_byte, end_byte = inner_start_byte, is_single_tag = false }
end

-- Returns the root element, whose name is "", or nil and the reason.
-- markup_language: "XHTML" is read like "HTML", but "<p/>" is an empty element, as in EPUB. In "HTML", it is a start tag.
-- pause_if_slice_is_over: Called regularly, if it's given, so that a long text can be parsed in slices.
function M.parse(text, markup_language, pause_if_slice_is_over)
	--: is(text, String); is(markup_language, OneOf("XML", "HTML", "XHTML")); is(pause_if_slice_is_over, Optional(Function({}, {})))
	--: returns(Optional(SourceElement), Optional(String))
	local is_html = markup_language ~= "XML"
	local root = create_element("", "", {}, 0, 0)
	root.end_byte, root.inner_end_byte = #text, #text
	local open_elements = { root }
	--: is(open_elements, List(SourceElement))
	local search_position = 1
	local function append_node(node)
		--: is(node, SourceNode)
		--: returns()
		local parent = open_elements[#open_elements] or root
		parent.child_nodes[#parent.child_nodes + 1] = node
	end
	local function append_text(start_byte, end_byte)
		--: is(start_byte, Number); is(end_byte, Number)
		--: returns()
		if end_byte > start_byte then append_node({ discriminator = "text", start_byte = start_byte, end_byte = end_byte }) end
	end
	-- Ends all that is open down to this one, whose end tag reaches from `from` to `to`.
	local function close_elements(depth, end_tag_start_byte, end_tag_end_byte)
		--: is(depth, Number); is(end_tag_start_byte, Number); is(end_tag_end_byte, Number)
		--: returns()
		while #open_elements >= depth do
			local closed_element = table.remove(open_elements)
			if closed_element then closed_element.inner_end_byte, closed_element.end_byte = end_tag_start_byte, #open_elements + 1 == depth and end_tag_end_byte or end_tag_start_byte end
		end
	end
	local text_start_byte = 0
	while true do
		if pause_if_slice_is_over then pause_if_slice_is_over() end
		local tag_position = text:find("<", search_position, true)
		if not tag_position then break end
		local next_character, tag_end_byte = text:sub(tag_position + 1, tag_position + 1), nil
		--: is(tag_end_byte, Optional(Number))
		if text:sub(tag_position, tag_position + 3) == "<!--" then
			local _, markup_end_position = text:find("-->", tag_position + 4, true)
			if not markup_end_position and not is_html then return nil, "unclosed comment" end
			tag_end_byte = markup_end_position or #text
			append_text(text_start_byte, tag_position - 1)
		elseif not is_html and text:sub(tag_position, tag_position + 8) == "<![CDATA[" then
			return nil, "CDATA sections aren't supported"
		elseif next_character == "!" or next_character == "?" then
			local markup_end_position = text:find(">", tag_position, true)
			-- Declarations could define names for texts, as lua/net/xml.lua says.
			if not is_html and text:find("^<!DOCTYPE[^>]*%[", tag_position) then return nil, "a DOCTYPE with an internal subset isn't supported" end
			tag_end_byte = markup_end_position or #text
			append_text(text_start_byte, tag_position - 1)
		elseif next_character == "/" then
			local name, end_position = text:match("^</([^%s>]+)[^>]*>()", tag_position)
			if name and end_position then
				if is_html then name = name:lower() end
				append_text(text_start_byte, tag_position - 1)
				local local_name, depth = name:match("[^:]*$") or name, nil
				--: is(depth, Optional(Number))
				for i = #open_elements, 2, -1 do
					local open_element = open_elements[i]
					if open_element and open_element.name == local_name then depth = i break end
					if not is_html then return nil, "unmatched closing tag: " .. name end
				end
				if depth then close_elements(depth, tag_position - 1, end_position - 1) elseif not is_html then return nil, "unmatched closing tag: " .. name end
				tag_end_byte = end_position - 1
			elseif not is_html then return nil, "malformed closing tag" end
		else
			local start_tag = parse_start_tag(text, tag_position, is_html)
			if start_tag then
				append_text(text_start_byte, tag_position - 1)
				local prefix, name = start_tag.name:match("^([^:]*):(.+)$")
				if is_html then prefix, name = "", start_tag.name:lower() end
				name = name or start_tag.name
				if is_html then
					if PARAGRAPH_ENDING_ELEMENTS[name] then
						-- Only one that is right around it, as an inline element in between would be broken.
						local innermost_element = open_elements[#open_elements]
						if innermost_element and innermost_element.name == "p" then close_elements(#open_elements, tag_position - 1, tag_position - 1) end
					end
					local implied_end_tags = IMPLIED_END_TAGS[name]
					local ended_names, boundary_names = implied_end_tags and implied_end_tags[1], implied_end_tags and implied_end_tags[2]
					if ended_names and boundary_names then
						local depth = nil
						--: is(depth, Optional(Number))
						for i = #open_elements, 2, -1 do
							local open_element = open_elements[i]
							if not open_element or boundary_names[open_element.name] then break end
							if ended_names[open_element.name] then depth = i end
						end
						if depth then close_elements(depth, tag_position - 1, tag_position - 1) end
					end
				end
				if #open_elements > MAX_DEPTH then return nil, "elements are nested too deep" end
				local element = create_element(name, prefix or "", start_tag.attributes, tag_position - 1, start_tag.after - 1)
				append_node(element)
				if is_html and VOID_ELEMENTS[name] or start_tag.is_single and markup_language ~= "HTML" then element.is_single_tag = true
				elseif is_html and RAW_TEXT_ELEMENTS[name] then
					local content_end_position = text:find("</" .. name:gsub("%a", function(letter) return "[" .. letter .. letter:upper() .. "]" end), start_tag.after) or #text + 1
					local end_tag_end_position = text:match("^[^>]*>()", content_end_position) or #text + 1
					if content_end_position - 1 > start_tag.after - 1 then element.child_nodes[1] = { discriminator = "text", start_byte = start_tag.after - 1, end_byte = content_end_position - 1 } end
					element.inner_end_byte, element.end_byte = content_end_position - 1, end_tag_end_position - 1
					start_tag.after = end_tag_end_position
				else open_elements[#open_elements + 1] = element end
				tag_end_byte = start_tag.after - 1
			elseif not is_html then return nil, ("there is a tag that isn't one at byte %d"):format(tag_position - 1) end
		end
		if tag_end_byte then
			search_position, text_start_byte = tag_end_byte + 1, tag_end_byte
		else search_position = tag_position + 1 end
	end
	append_text(text_start_byte, #text)
	if #open_elements > 1 then
		if not is_html then return nil, "unclosed element: " .. (open_elements[#open_elements] or root).name end
		close_elements(2, #text, #text)
	end
	return root
end

-- Returns all text in the element, decoded.
function M.get_text_content(text, element, is_html)
	--: is(text, String); is(element, SourceElement); is(is_html, Boolean)
	--: returns(String)
	local segments = {}
	--: is(segments, List(String))
	for _, node in ipairs(element.child_nodes) do
		if node.discriminator == "text" then segments[#segments + 1] = decode_character_references(text:sub(node.start_byte + 1, node.end_byte), is_html) else segments[#segments + 1] = M.get_text_content(text, node, is_html) end
	end
	return table.concat(segments)
end

-- Returns the direct children with this name, or all of them if name is nil.
function M.list_child_elements(element, name)
	--: is(element, SourceElement); is(name, Optional(String))
	--: returns(List(SourceElement))
	local child_elements = {}
	--: is(child_elements, List(SourceElement))
	for _, node in ipairs(element.child_nodes) do
		if node.discriminator == "element" then
			if not name or node.name == name then child_elements[#child_elements + 1] = node end
		else continue end
	end
	return child_elements
end
-- Returns the first direct child with this name, or nil.
function M.find_child_element(element, name)
	--: is(element, SourceElement); is(name, String)
	--: returns(Optional(SourceElement))
	return M.list_child_elements(element, name)[1]
end

-- Returns the value of an attribute, or nil. The name has no prefix, and matches attributes with any prefix.
function M.find_attribute_by_local_name(element, name)
	--: is(element, SourceElement); is(name, String)
	--: returns(Optional(String))
	local exact_value = element.attributes[name]
	if exact_value then return exact_value end
	for qualified_name, value in pairs(element.attributes) do if qualified_name:match("^[^:]*:(.+)$") == name then return value end end
	return nil
end

local ESCAPES = { ["<"] = "&lt;", [">"] = "&gt;", ["&"] = "&amp;", ['"'] = "&quot;" }
--: is(ESCAPES, Map(String, String))
-- Escapes a text for use between tags or in an attribute with double quotation marks.
function M.escape_text(text)
	--: is(text, String)
	--: returns(String)
	return (text:gsub('[<>&"]', ESCAPES))
end
M.decode_character_references = decode_character_references

return M
