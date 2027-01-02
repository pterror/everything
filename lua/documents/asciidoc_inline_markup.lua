-- Parses the inline markup of AsciiDoc as Asciidoctor does: https://docs.asciidoctor.org/asciidoc/latest/text/, macros/ and subs/.
-- Asciidoctor replaces one kind of markup after the other in the whole text. Here the text is read once, and what is inside a marked text is
-- read by itself, so markup that overlaps isn't supported.
local document_parsing_session = require("documents.document_parsing_session")
local documents = require("documents.document")
local line_based_markup = require("documents.line_based_markup")
local segmentation = require("unicode.segmentation")
local source_mapped_xml = require("documents.source_mapped_xml")
local utf8 = require("unicode.utf8")

local M = {}

--: local Mark = documents.InlineMark
--: local JoinedMarkup = line_based_markup.JoinedMarkup

-- The value of an attribute from a definition on. attribute_value: nil if it was unset.
--: AsciidocAttributeDefinition = { attribute_version = Number, document_attribute_value = Optional(String) }
-- An inline link that is resolved once the whole document was read.
--: AsciidocPendingLink = { pending_reference_mark = documents.LinkMark, reference_id = String }
--: AsciidocTarget = { target_text_block = Optional(documents.TextBlock), reference_text = Optional(String) }
-- attribute_definitions: By name, in ascending order of their versions. Texts are parsed after the whole document was read, and get the
-- values that were defined before them.
-- current_attribute_version: That of the text that is parsed.
-- expanded_byte_count: How much text attribute references have added to the document so far.
-- footnote_ids: The footnotes with an id that were already shown.
--: AsciidocInlineContext = {
--:   inline_session = document_parsing_session.DocumentParsingSession, attribute_definitions = Map(String, List(AsciidocAttributeDefinition)), current_attribute_version = Number, expanded_byte_count = Number, inline_links = List(AsciidocPendingLink), reference_targets_by_id = Map(String, AsciidocTarget),
--:   footnote_ids = Set(String),
--: }
-- positional_values: Without the named ones, but their number counts them.
--: AsciidocElementAttributes = { positional_values = Map(Number, String), named_values = Map(String, String) }

-- An attribute can contain others, so a short document could become a very long one.
local MAX_EXPANDED_BYTES = 2 ^ 18
local MAX_INLINE_DEPTH = 8
local MAX_MACRO_NAME_BYTES = 12
-- A heading can be long, and have many references.
local MAX_REFERENCE_TEXT_BYTES = 300
local MAX_EMAIL_NAME_BYTES = 64
local MAX_ANCHOR_BYTES = 300
local MAX_BRACKET_DEPTH = 10

-- https://docs.asciidoctor.org/asciidoc/latest/attributes/character-replacement-ref/
local CHARACTER_ATTRIBUTES = {
	blank = "", empty = "", sp = " ", nbsp = "\u{A0}", zwsp = "\u{200B}", wj = "\u{2060}", apos = "'", quot = '"', lsquo = "‘", rsquo = "’", ldquo = "“", rdquo = "”", deg = "°", plus = "+", brvbar = "¦", vbar = "|", amp = "&", lt = "<", gt = ">",
	startsb = "[", endsb = "]", caret = "^", asterisk = "*", tilde = "~", backslash = "\\", backtick = "`", ["two-colons"] = "::", ["two-semicolons"] = ";;", cpp = "C++", cxx = "C++", pp = "++",
} --: is(CHARACTER_ATTRIBUTES, Map(String, String))
local URL_SCHEMES = { http = true, https = true, ftp = true, irc = true, file = true } --: is(URL_SCHEMES, Set(String))
-- What follows the name of a macro: "[" if it has no target.
local MACRO_NAMES = { link = true, mailto = true, image = true, icon = true, kbd = true, btn = true, menu = true, xref = true, footnote = true, footnoteref = true, stem = true, latexmath = true, asciimath = true, pass = true, anchor = true, indexterm = true, indexterm2 = true } --: is(MACRO_NAMES, Set(String))
local STYLE_BY_MARKER = { ["*"] = "strong", ["_"] = "emphasized", ["^"] = "raised", ["~"] = "lowered", ["#"] = "highlighted" } --: is(STYLE_BY_MARKER, Map(String, documents.InlineStyle))
local STYLE_BY_ROLE = { ["line-through"] = "struck", underline = "underlined", strike = "struck", strikethrough = "struck" } --: is(STYLE_BY_ROLE, Map(String, documents.InlineStyle))

-- Attributes -------------------------------------------------------------------------------------------------------------------

-- Returns the value that an attribute has in this version, or nil if it isn't set.
function M.find_attribute_value(context, name, attribute_version)
	--: is(context, AsciidocInlineContext); is(name, String); is(attribute_version, Number)
	--: returns(Optional(String))
	local definitions = context.attribute_definitions[name:lower()]
	if not definitions then return nil end
	local low, high = 0, #definitions
	while low < high do
		local middle = math.floor((low + high + 1) / 2)
		local definition = definitions[middle]
		if definition and definition.attribute_version <= attribute_version then low = middle else high = middle - 1 end
	end
	local definition = definitions[low]
	return definition and definition.document_attribute_value
end

-- Replaces the references to attributes, such as {name}, by their values. Those to characters stay, as the characters aren't markup.
function M.expand_attribute_references(context, joined_markup, attribute_version)
	--: is(context, AsciidocInlineContext); is(joined_markup, JoinedMarkup); is(attribute_version, Number)
	--: returns(JoinedMarkup)
	local markup, position, copied_position = joined_markup.joined_text, 1, 1
	local parts, part_offsets, part_source_bytes, byte_count, line = {}, {}, {}, 0, 1 --: is(parts, List(String)); is(part_offsets, List(Number)); is(part_source_bytes, List(Number)); is(byte_count, Number); is(line, Number)
	local line_offsets, line_source_bytes = joined_markup.joined_line_offsets, joined_markup.joined_line_source_bytes
	if not markup:find("{%w") then return joined_markup end
	-- Copies the markup before this position, with where its lines come from.
	local function copy_up_to(end_position)
		--: is(end_position, Number)
		--: returns()
		if end_position <= copied_position then return end
		while (line_offsets[line + 1] or math.huge) < copied_position do line = line + 1 end
		part_offsets[#part_offsets + 1], part_source_bytes[#part_source_bytes + 1] = byte_count, (line_source_bytes[line] or 0) + copied_position - 1 - (line_offsets[line] or 0)
		while (line_offsets[line + 1] or math.huge) < end_position - 1 do
			line = line + 1
			part_offsets[#part_offsets + 1], part_source_bytes[#part_source_bytes + 1] = byte_count + (line_offsets[line] or 0) - copied_position + 1, line_source_bytes[line] or 0
		end
		parts[#parts + 1], byte_count = markup:sub(copied_position, end_position - 1), byte_count + end_position - copied_position
		copied_position = end_position
	end
	while true do
		context.inline_session.pause_if_slice_is_over()
		local reference_position = markup:find("{%w", position)
		if not reference_position then break end
		local name = markup:sub(reference_position + 1, reference_position + 100):match("^([%w_][%w_%-]*)}")
		-- A literal text, such as `+{name}+`, has none.
		local is_literal = markup:byte(reference_position - 1) == 92 or markup:byte(reference_position - 1) == 43 and name ~= nil and markup:byte(reference_position + #name + 2) == 43
		if not name or is_literal or CHARACTER_ATTRIBUTES[name] then position = reference_position + 1 continue end
		local value = M.find_attribute_value(context, name, attribute_version)
		if not value or context.expanded_byte_count + #value > MAX_EXPANDED_BYTES then
			-- One that isn't defined is shown as it is, as it can also be ordinary text, such as a part of a formula.
			if value then context.inline_session.report_unread_content("the value of an attribute", "values of attributes", "they are too long") end
			position = reference_position + 1
			continue
		end
		copy_up_to(reference_position)
		context.expanded_byte_count = context.expanded_byte_count + #value + 1
		part_offsets[#part_offsets + 1], part_source_bytes[#part_source_bytes + 1] = byte_count, (part_source_bytes[#part_source_bytes] or line_source_bytes[1] or 0) + byte_count - (part_offsets[#part_offsets] or 0)
		parts[#parts + 1], byte_count = value, byte_count + #value
		position = reference_position + #name + 2
		copied_position = position
	end
	copy_up_to(#markup + 1)
	return { joined_text = table.concat(parts), joined_line_offsets = part_offsets, joined_line_source_bytes = part_source_bytes }
end

-- Parses the text between the brackets of a macro or block, such as: source,ruby,title="A, b".
function M.parse_element_attributes(attribute_list)
	--: is(attribute_list, String)
	--: returns(AsciidocElementAttributes)
	local positional_values, named_values, position, number = {}, {}, 1, 0 --: is(positional_values, Map(Number, String)); is(named_values, Map(String, String)); is(position, Number)
	while position <= #attribute_list do
		position = attribute_list:find("[^ \t]", position) or #attribute_list + 1
		if position > #attribute_list and number > 0 then break end
		number = number + 1
		local name = attribute_list:sub(position, position + 100):match("^([%w_%-]+) *=")
		if name then position = (attribute_list:find("=", position, true) or position) + 1 end
		local value_position = attribute_list:find("[^ \t]", position) or position
		local quote_character, value = attribute_list:sub(value_position, value_position), "" --: is(value, String)
		local quoted_value_end = nil --: is(quoted_value_end, Optional(Number))
		if quote_character == '"' or quote_character == "'" then
			quoted_value_end = attribute_list:find(quote_character, value_position + 1, true)
			while quoted_value_end and attribute_list:byte(quoted_value_end - 1) == 92 do quoted_value_end = attribute_list:find(quote_character, quoted_value_end + 1, true) end
		end
		if quoted_value_end then
			value = attribute_list:sub(value_position + 1, quoted_value_end - 1):gsub("\\" .. quote_character, quote_character)
			position = (attribute_list:find(",", quoted_value_end, true) or #attribute_list + 1) + 1
		else
			local value_end = attribute_list:find(",", position, true) or #attribute_list + 1
			value = line_based_markup.remove_trailing_space(attribute_list:sub(value_position, value_end - 1))
			position = value_end + 1
		end
		if name then named_values[name:lower()] = value else positional_values[number] = value end
	end
	return { positional_values = positional_values, named_values = named_values }
end

-- Returns the length for an image, which is in pixels if it has no unit.
function M.html_length_from_attribute(value)
	--: is(value, Optional(String))
	--: returns(Optional(String))
	return value and line_based_markup.html_length_from_css_length(value) or nil
end

-- Returns the address of an image. The attribute imagesdir precedes relative paths.
function M.get_image_destination(context, target, attribute_version)
	--: is(context, AsciidocInlineContext); is(target, String); is(attribute_version, Number)
	--: returns(String)
	local images_folder = M.find_attribute_value(context, "imagesdir", attribute_version) or ""
	if images_folder == "" or target:find("^/") or target:find("^%a[%w+.%-]*:") then return target end
	return images_folder:gsub("/$", "") .. "/" .. target
end

-- The parser -------------------------------------------------------------------------------------------------------------------

local function is_word_character_before(text, position)
	--: is(text, String); is(position, Number)
	--: returns(Boolean)
	local byte = position > 1 and text:byte(position - 1) or 32
	if byte < 128 then return byte == 95 or text:find("^%w", position - 1) ~= nil and position > 1 end
	local start_position = position - 1
	while start_position > 1 and start_position > position - 4 and text:find("^[\128-\191]", start_position) do start_position = start_position - 1 end
	return segmentation.is_letter_or_number(utf8.decode_lossy(text:sub(start_position, position - 1))[1] or 32)
end
local function is_word_character_at(text, position)
	--: is(text, String); is(position, Number)
	--: returns(Boolean)
	local character = text:match("^[%z\1-\127\194-\244][\128-\191]*", position) or ""
	if #character <= 1 then return character:find("^[%w_]$") ~= nil end
	return segmentation.is_letter_or_number(utf8.decode_lossy(character)[1] or 32)
end

local AsciidocInlineParser = {}
AsciidocInlineParser.__index = AsciidocInlineParser

-- A part of the markup that is parsed by itself. range_offset: How much of the markup precedes it.
-- unparsed_range_position: Text from here on hasn't been added yet.
-- missing_range_ends: The markers that don't occur in the rest of it any more.
-- macro_target_end: The first space or bracket after the last position at which the target of a macro was searched. It's also the next one
-- for all positions up to there.
-- found_range_ends: Where each marker was found last. It's the next one for all positions up to there.
--: AsciidocRange = { range_text = String, range_offset = Number, range_depth = Number, unparsed_range_position = Number, missing_range_ends = Set(String), found_range_ends = Map(String, Number), macro_target_end = Number }

function AsciidocInlineParser.new(context, joined_markup, keeps_line_breaks)
	--: is(context, AsciidocInlineContext); is(joined_markup, JoinedMarkup); is(keeps_line_breaks, Boolean)
	return setmetatable({ context = context, markup_text = joined_markup.joined_text, builder = line_based_markup.MarkedTextBuilder.new(joined_markup), keeps_line_breaks = keeps_line_breaks }, AsciidocInlineParser)
end

function AsciidocInlineParser:add_mark(mark)
	--: is(mark, Mark)
	--: returns()
	if self.context.inline_session.count_document_parts(1) then self.builder:add_built_mark(mark) end
end

-- Adds the text of the range before this position, which has no other markup.
function AsciidocInlineParser:flush_plain_text(range, position)
	--: is(range, AsciidocRange); is(position, Number)
	--: returns()
	if position > range.unparsed_range_position then
		self.builder:add_markup_part(range.range_offset + range.unparsed_range_position, range.range_offset + position - 1)
		range.unparsed_range_position = position
	end
end

function AsciidocInlineParser:add_replacement(range, position, text)
	--: is(range, AsciidocRange); is(position, Number); is(text, String)
	--: returns()
	self.builder:add_replacement_text(text, math.max(1, math.min(#self.markup_text, range.range_offset + position)))
end

-- Adds a part without markup, whose lines are joined.
function AsciidocInlineParser:add_literal_text(range, first_position, last_position)
	--: is(range, AsciidocRange); is(first_position, Number); is(last_position, Number)
	--: returns()
	local text, position = range.range_text:sub(first_position, last_position), 1
	while position <= #text do
		local line_end = text:find("\n", position, true) or #text + 1
		if line_end > position then self.builder:add_markup_part(range.range_offset + first_position + position - 1, range.range_offset + first_position + line_end - 2) end
		if line_end <= #text then self:add_replacement(range, first_position + line_end - 1, self.keeps_line_breaks and "\n" or " ") end
		position = line_end + 1
	end
end

-- Parses a part of the range.
function AsciidocInlineParser:parse_inner_range(range, first_position, last_position)
	--: is(range, AsciidocRange); is(first_position, Number); is(last_position, Number)
	--: returns()
	if last_position < first_position then return end
	if range.range_depth >= MAX_INLINE_DEPTH then return self:add_literal_text(range, first_position, last_position) end
	self:parse_range({ range_text = range.range_text:sub(first_position, last_position), range_offset = range.range_offset + first_position - 1, range_depth = range.range_depth + 1, unparsed_range_position = 1, missing_range_ends = {}, found_range_ends = {}, macro_target_end = 0 })
end

-- Returns the next place with this text that is accepted, or nil. is_accepted: Always the same function for a text.
function AsciidocInlineParser:find_range_end(range, end_text, first_position, is_accepted)
	--: is(range, AsciidocRange); is(end_text, String); is(first_position, Number); is(is_accepted, Function({ Number }, { Boolean }))
	--: returns(Optional(Number))
	if range.missing_range_ends[end_text] then return nil end
	local position, known_end = first_position, range.found_range_ends[end_text]
	if known_end and known_end >= first_position then return known_end end
	while true do
		local end_position = range.range_text:find(end_text, position, true)
		if not end_position then
			range.missing_range_ends[end_text] = true
			return nil
		end
		if is_accepted(end_position) then
			range.found_range_ends[end_text] = end_position
			return end_position
		end
		position = end_position + 1
		self.context.inline_session.pause_if_slice_is_over()
	end
end

-- Returns the position of the bracket that ends the text which begins here. "\]" doesn't end it.
function AsciidocInlineParser:find_closing_bracket(range, first_position)
	--: is(range, AsciidocRange); is(first_position, Number)
	--: returns(Optional(Number))
	return self:find_range_end(range, "]", first_position, function(position) return range.range_text:byte(position - 1) ~= 92 end)
end

-- The same for a footnote, whose text can contain links with brackets. Those nested deeper than MAX_BRACKET_DEPTH aren't supported, which
-- also limits how often a part of the text is searched.
function AsciidocInlineParser:find_footnote_end(range, first_position)
	--: is(range, AsciidocRange); is(first_position, Number)
	--: returns(Optional(Number))
	local text, position, depth = range.range_text, first_position, 1 --: is(position, Number)
	while depth <= MAX_BRACKET_DEPTH do
		local bracket_position = text:find("[%[%]]", position)
		if not bracket_position then break end
		if text:byte(bracket_position - 1) ~= 92 then depth = depth + (text:byte(bracket_position) == 91 and 1 or -1) end
		if depth == 0 then return bracket_position end
		position = bracket_position + 1
		self.context.inline_session.pause_if_slice_is_over()
	end
	return self:find_closing_bracket(range, first_position)
end

--: AsciidocQuote = { quote_marker = String, quote_content_position = Number, quote_end = Number }
-- Finds the marked text that begins at the position, such as *strong* or **str**ong.
function AsciidocInlineParser:find_quote(range, position)
	--: is(range, AsciidocRange); is(position, Number)
	--: returns(Optional(AsciidocQuote))
	local text = range.range_text
	local marker = text:sub(position, position)
	if marker == "^" or marker == "~" then
		local content_position = position + 1
		if not text:find("^%S", content_position) then return nil end
		local end_position = self:find_range_end(range, marker, content_position + 1, function() return true end)
		if not end_position or text:sub(content_position, end_position - 1):find("%s") then return nil end
		return { quote_marker = marker, quote_content_position = content_position, quote_end = end_position }
	end
	if text:sub(position + 1, position + 1) == marker then
		local end_position = self:find_range_end(range, marker .. marker, position + 3, function() return true end)
		if end_position then
			-- The last of several markers, as in ***a***.
			while text:sub(end_position + 2, end_position + 2) == marker do end_position = end_position + 1 end
			return { quote_marker = marker .. marker, quote_content_position = position + 2, quote_end = end_position }
		end
	end
	local previous_character = position > 1 and text:sub(position - 1, position - 1) or " "
	if is_word_character_before(text, position) or previous_character:find("[&;:}]") or marker == "`" and previous_character:find("[\"'`]") or not text:find("^[^%s]", position + 1) then return nil end
	local end_position = self:find_range_end(range, marker, position + 2, function(end_position)
		return not text:find("^%s", end_position - 1) and not is_word_character_at(text, end_position + 1) and not (marker == "`" and text:find("^[\"'`]", end_position + 1))
	end)
	return end_position and { quote_marker = marker, quote_content_position = position + 1, quote_end = end_position } or nil
end

-- Each of these functions parses the markup that can begin at the position. They return the position after it, or nil if there is none.

-- role: From the brackets before the text, or nil if it has none. first_position: Where the brackets begin.
function AsciidocInlineParser:parse_quote(range, first_position, position, role)
	--: is(range, AsciidocRange); is(first_position, Number); is(position, Number); is(role, Optional(String))
	--: returns(Optional(Number))
	local quote = self:find_quote(range, position)
	if not quote then return nil end
	self:flush_plain_text(range, first_position)
	local start_byte, text, marker, content_position, last_position = self.builder.built_byte_count, range.range_text, quote.quote_marker:sub(1, 1), quote.quote_content_position, quote.quote_end - 1
	if marker == "`" and last_position > content_position and text:byte(content_position) == 43 and text:byte(last_position) == 43 then self:add_literal_text(range, content_position + 1, last_position - 1) else self:parse_inner_range(range, content_position, last_position) end
	local end_byte, style = self.builder.built_byte_count, STYLE_BY_MARKER[marker]
	if marker == "`" then self:add_mark({ discriminator = "code", start_byte = start_byte, end_byte = end_byte }) end
	for role_name in (role or ""):gmatch("[%w_%-]+") do
		local role_style = STYLE_BY_ROLE[role_name]
		if role_style then self:add_mark({ discriminator = "style", start_byte = start_byte, end_byte = end_byte, text_style = role_style }) else self.context.inline_session.report_unread_content("the role " .. role_name, "the role " .. role_name, "what it looks like isn't in the file") end
	end
	-- With a role, "#" only says what the role applies to.
	if style and not (marker == "#" and role) then self:add_mark({ discriminator = "style", start_byte = start_byte, end_byte = end_byte, text_style = style }) end
	return quote.quote_end + #quote.quote_marker
end

-- anchor_text: What references to it show, or nil if they show the text at the anchor. anchor_end: The position after it.
--: AsciidocAnchor = { anchor_id = String, anchor_text = Optional(String), anchor_end = Number, is_bibliography_entry = Boolean }
-- Parses [[id]], [[id,text]], [[[id]]] or [[[id,text]]], which begins at the position.
local function parse_anchor(markup, position)
	--: is(markup, String); is(position, Number)
	--: returns(Optional(AsciidocAnchor))
	local anchor = markup:sub(position, position + MAX_ANCHOR_BYTES)
	local closing_position = anchor:find("]]", 3, true)
	if not closing_position then return nil end
	local is_bibliography_entry = anchor:byte(3) == 91 and anchor:byte(closing_position + 2) == 93
	local content = anchor:sub(is_bibliography_entry and 4 or 3, closing_position - 1)
	local id = content:match("^[%a_:][^%s,%]]*")
	if not id or #content > #id and content:byte(#id + 1) ~= 44 or content:find("]", 1, true) then return nil end
	local label = content:sub(#id + 2):gsub("^ +", "")
	local anchor_text = label ~= "" and label or nil --: is(anchor_text, Optional(String))
	if is_bibliography_entry then anchor_text = "[" .. (anchor_text or id) .. "]" end
	return { anchor_id = id, anchor_text = anchor_text, anchor_end = position + closing_position + (is_bibliography_entry and 2 or 1), is_bibliography_entry = is_bibliography_entry }
end
-- Parses the macro anchor:id[text], which begins at the position.
local function parse_anchor_macro(markup, position)
	--: is(markup, String); is(position, Number)
	--: returns(Optional(AsciidocAnchor))
	local anchor = markup:sub(position, position + MAX_ANCHOR_BYTES)
	local bracket_position = anchor:find("[", 1, true)
	local closing_position = bracket_position and anchor:find("]", bracket_position, true)
	if not bracket_position or not closing_position then return nil end
	local id, label = anchor:sub(#"anchor:" + 1, bracket_position - 1), anchor:sub(bracket_position + 1, closing_position - 1)
	if id == "" or id:find("[%s%]]") then return nil end
	return { anchor_id = id, anchor_text = label ~= "" and label or nil, anchor_end = position + closing_position, is_bibliography_entry = false }
end

-- [role]#text#, [[id]] and [[[id]]].
function AsciidocInlineParser:parse_opening_bracket(range, position)
	--: is(range, AsciidocRange); is(position, Number)
	--: returns(Optional(Number))
	local text = range.range_text
	if text:byte(position + 1) == 91 then
		local anchor = parse_anchor(text, position)
		if not anchor then return nil end
		self:flush_plain_text(range, position)
		if anchor.is_bibliography_entry then self:add_replacement(range, position, anchor.anchor_text or "") end
		return anchor.anchor_end
	end
	local role, marker_position = text:sub(position, position + 200):match("^%[([^%[%]\n]+)%]()[*_`#^~]")
	if not role or type(marker_position) ~= "number" or is_word_character_before(text, position) and text:sub(position + marker_position - 1, position + marker_position - 1) ~= text:sub(position + marker_position, position + marker_position) then return nil end
	return self:parse_quote(range, position, position + marker_position - 1, role)
end

-- "`text`" and '`text`'.
function AsciidocInlineParser:parse_quotation_mark(range, position)
	--: is(range, AsciidocRange); is(position, Number)
	--: returns(Optional(Number))
	local text = range.range_text
	local mark = text:sub(position, position)
	if text:byte(position + 1) == 96 and not is_word_character_before(text, position) and text:find("^%S", position + 2) then
		local end_position = self:find_range_end(range, "`" .. mark, position + 3, function(end_position) return not text:find("^%s", end_position - 1) and not is_word_character_at(text, end_position + 2) end)
		if end_position then
			self:flush_plain_text(range, position)
			self:add_replacement(range, position, mark == '"' and "“" or "‘")
			self:parse_inner_range(range, position + 2, end_position - 1)
			self:add_replacement(range, end_position, mark == '"' and "”" or "’")
			return end_position + 2
		end
	end
	if mark == "'" and is_word_character_before(text, position) and is_word_character_at(text, position + 1) then
		self:flush_plain_text(range, position)
		self:add_replacement(range, position, "’")
		return position + 1
	end
	return nil
end

-- Raw HTML or other text that isn't parsed.
function AsciidocInlineParser:add_raw_text(range, first_position, last_position)
	--: is(range, AsciidocRange); is(first_position, Number); is(last_position, Number)
	--: returns()
	local start_byte = self.builder.built_byte_count
	self:add_literal_text(range, first_position, last_position)
	if not range.range_text:sub(first_position, last_position):find("<[%a/!]") then return end
	self.context.inline_session.report_unread_content("raw HTML", "parts in raw HTML", "it's only shown as code")
	self:add_mark({ discriminator = "code", start_byte = start_byte, end_byte = self.builder.built_byte_count })
end

-- +literal+, ++literal++ and +++raw+++.
function AsciidocInlineParser:parse_plus(range, position)
	--: is(range, AsciidocRange); is(position, Number)
	--: returns(Optional(Number))
	local text = range.range_text
	local marker = text:sub(position, position + 2) == "+++" and "+++" or text:sub(position, position + 1) == "++" and "++" or "+"
	if marker == "+" and (is_word_character_before(text, position) or not text:find("^%S", position + 1)) then return nil end
	local end_position = self:find_range_end(range, marker, position + #marker + 1, function(end_position) return marker ~= "+" or not text:find("^%s", end_position - 1) and not is_word_character_at(text, end_position + 1) and text:byte(end_position + 1) ~= 43 end)
	if not end_position then return nil end
	self:flush_plain_text(range, position)
	if marker == "+++" then self:add_raw_text(range, position + 3, end_position - 1) else self:add_literal_text(range, position + #marker, end_position - 1) end
	return end_position + #marker
end

-- {name} of a character, as the others were expanded before.
function AsciidocInlineParser:parse_character_attribute(range, position)
	--: is(range, AsciidocRange); is(position, Number)
	--: returns(Optional(Number))
	local name = range.range_text:sub(position, position + 30):match("^{([%l%-]+)}")
	local character = name and CHARACTER_ATTRIBUTES[name]
	if not name or not character then return nil end
	self:flush_plain_text(range, position)
	self:add_replacement(range, position, character)
	return position + #name + 2
end

function AsciidocInlineParser:add_link(start_byte, destination)
	--: is(start_byte, Number); is(destination, String)
	--: returns()
	self:add_mark({ discriminator = "link", start_byte = start_byte, end_byte = self.builder.built_byte_count, destination = destination, title = nil })
end

-- Adds the text of a link, which can be followed by attributes, or fallback_text if there is none.
function AsciidocInlineParser:add_link_text(range, first_position, last_position, fallback_text)
	--: is(range, AsciidocRange); is(first_position, Number); is(last_position, Number); is(fallback_text, String)
	--: returns()
	local link_text = range.range_text:sub(first_position, last_position)
	if link_text:find("[%w_]=") or link_text:find('^"') then
		local attributes = M.parse_element_attributes(link_text)
		local shown_text = attributes.positional_values[1] or ""
		local text_position = shown_text ~= "" and link_text:find(shown_text, 1, true)
		if text_position then first_position, last_position = first_position + text_position - 1, first_position + text_position + #shown_text - 2 else last_position = first_position - 1 end
	elseif link_text:sub(-1) == "^" then last_position = last_position - 1 end
	if last_position < first_position then return self:add_replacement(range, first_position, fallback_text) end
	self:parse_inner_range(range, first_position, last_position)
end

-- <<id>> and <<id,text>>, or xref:id[text]. text_position: nil if there is no text.
function AsciidocInlineParser:add_cross_reference(range, position, target, first_text_position, last_text_position)
	--: is(range, AsciidocRange); is(position, Number); is(target, String); is(first_text_position, Number); is(last_text_position, Number)
	--: returns()
	local start_byte, context = self.builder.built_byte_count, self.context
	local path, fragment = target:match("^(.-)#(.*)$")
	local is_document = path and path ~= "" or not path and target:find("%.adoc$") or target:find("%.asciidoc$")
	if is_document then
		local file = path or target
		-- The extension can be left out before a fragment.
		local destination = (file:find("%.%w+$") and file or file .. ".adoc") .. (fragment and fragment ~= "" and "#" .. fragment or "")
		self:add_link_text(range, first_text_position, last_text_position, file)
		return self:add_link(start_byte, destination)
	end
	local id = fragment or target
	local reference_target = context.reference_targets_by_id[id]
	local heading = reference_target and reference_target.target_text_block
	local target_text = reference_target and reference_target.reference_text or heading and heading.discriminator == "heading" and heading.text or ""
	self:add_link_text(range, first_text_position, last_text_position, target_text ~= "" and #target_text <= MAX_REFERENCE_TEXT_BYTES and target_text or "[" .. id .. "]")
	if self.builder.built_byte_count == start_byte or not context.inline_session.count_document_parts(1) then return end
	local link_mark = { discriminator = "link", start_byte = start_byte, end_byte = self.builder.built_byte_count, destination = "#" .. id, title = nil } --: is(link_mark, documents.LinkMark)
	self.builder:add_built_mark(link_mark)
	local pending_link = { pending_reference_mark = link_mark, reference_id = id } --: is(pending_link, AsciidocPendingLink)
	context.inline_links[#context.inline_links + 1] = pending_link
end

function AsciidocInlineParser:parse_less_than(range, position)
	--: is(range, AsciidocRange); is(position, Number)
	--: returns(Optional(Number))
	local text = range.range_text
	if text:sub(position, position + 1) == "<<" then
		local end_position = text:find("^[%w_/.:{#\128-\255\"]", position + 2) and self:find_range_end(range, ">>", position + 3, function() return true end)
		if end_position then
			local comma_position = text:sub(position, end_position):find(",", 1, true)
			local target_end = comma_position and position + comma_position - 2 or end_position - 1
			local text_position = comma_position and target_end + 2 or end_position
			while comma_position and text:find("^%s", text_position) do text_position = text_position + 1 end
			self:flush_plain_text(range, position)
			self:add_cross_reference(range, position, line_based_markup.remove_trailing_space(text:sub(position + 2, target_end)), text_position, end_position - 1)
			return end_position + 2
		end
	end
	local arrow = text:sub(position, position + 1)
	if arrow == "<-" or arrow == "<=" then
		self:flush_plain_text(range, position)
		self:add_replacement(range, position, arrow == "<-" and "←" or "⇐")
		return position + 2
	end
	return nil
end

-- ((term)) is shown, and (((term, other term))) only is an entry of an index. Also (C), (R) and (TM).
function AsciidocInlineParser:parse_parenthesis(range, position)
	--: is(range, AsciidocRange); is(position, Number)
	--: returns(Optional(Number))
	local text = range.range_text
	local symbol = text:sub(position, position + 3):match("^%(%u+%)")
	local character = symbol == "(C)" and "©" or symbol == "(R)" and "®" or symbol == "(TM)" and "™" or nil
	if symbol and character then
		self:flush_plain_text(range, position)
		self:add_replacement(range, position, character)
		return position + #symbol
	end
	if text:sub(position, position + 1) ~= "((" then return nil end
	local is_hidden = text:sub(position, position + 2) == "((("
	local end_position = self:find_range_end(range, is_hidden and ")))" or "))", position + 3, function() return true end)
	if not end_position then return nil end
	self:flush_plain_text(range, position)
	if not is_hidden then self:parse_inner_range(range, position + 2, end_position - 1) end
	return end_position + (is_hidden and 3 or 2)
end

-- "--" between words or spaces, and "->".
function AsciidocInlineParser:parse_hyphen(range, position)
	--: is(range, AsciidocRange); is(position, Number)
	--: returns(Optional(Number))
	local text = range.range_text
	local replacement, next_position = nil, position + 2 --: is(replacement, Optional(String))
	if text:byte(position + 1) == 62 then replacement = "→"
	elseif text:byte(position + 1) == 45 and text:byte(position + 2) ~= 45 and text:byte(position - 1) ~= 45 then
		if is_word_character_before(text, position) and is_word_character_at(text, position + 2) then replacement = "—\u{200B}"
		elseif (position == 1 or text:find("^[ \n]", position - 1)) and (next_position > #text or text:find("^[ \n]", next_position)) then replacement = "—" end
	end
	if not replacement then return nil end
	self:flush_plain_text(range, position)
	self:add_replacement(range, position, replacement)
	return next_position
end

function AsciidocInlineParser:parse_line_end(range, position)
	--: is(range, AsciidocRange); is(position, Number)
	--: returns(Number)
	local text = range.range_text
	local is_break = position > 2 and text:sub(position - 2, position - 1) == " +" and range.unparsed_range_position <= position - 2
	self:flush_plain_text(range, is_break and position - 2 or position)
	range.unparsed_range_position = position
	self:add_replacement(range, position, (is_break or self.keeps_line_breaks) and "\n" or " ")
	return position + 1
end

-- https://example.org, https://example.org[text] and <https://example.org>.
function AsciidocInlineParser:parse_url(range, scheme, position)
	--: is(range, AsciidocRange); is(scheme, String); is(position, Number)
	--: returns(Optional(Number))
	local text = range.range_text
	local first_position = position - #scheme
	local is_in_angle_brackets = text:byte(first_position - 1) == 60 and range.unparsed_range_position < first_position
	local rest = text:match("^://[^%s<>%[%]]+", position)
	if not rest then return nil end
	local url_end = position + #rest - 1
	local start_byte = self.builder.built_byte_count
	if text:byte(url_end + 1) == 91 then
		local closing_position = self:find_closing_bracket(range, url_end + 2)
		if closing_position then
			self:flush_plain_text(range, first_position)
			start_byte = self.builder.built_byte_count
			local url = text:sub(first_position, url_end)
			self:add_link_text(range, url_end + 2, closing_position - 1, url)
			self:add_link(start_byte, url)
			return closing_position + 1
		end
	end
	local has_closing_bracket = is_in_angle_brackets and text:byte(url_end + 1) == 62
	if not has_closing_bracket then
		local has_parenthesis = rest:find("(", 1, true) ~= nil
		while url_end > position + 3 and (text:find("^[.,;:!?*_`'\"]", url_end) or text:byte(url_end) == 41 and not has_parenthesis) do url_end = url_end - 1 end
	end
	if url_end <= position + 2 then return nil end
	self:flush_plain_text(range, has_closing_bracket and first_position - 1 or first_position)
	start_byte = self.builder.built_byte_count
	self.builder:add_markup_part(range.range_offset + first_position, range.range_offset + url_end)
	self:add_link(start_byte, text:sub(first_position, url_end))
	return url_end + (has_closing_bracket and 2 or 1)
end

function AsciidocInlineParser:add_formula(range, name, first_position, last_position)
	--: is(range, AsciidocRange); is(name, String); is(first_position, Number); is(last_position, Number)
	--: returns()
	local start_byte, source = self.builder.built_byte_count, range.range_text:sub(first_position, last_position):gsub("\\%]", "]")
	self:add_replacement(range, first_position, source)
	local notation = name ~= "stem" and name or M.find_attribute_value(self.context, "stem", self.context.current_attribute_version) or ""
	if notation == "latexmath" or notation == "tex" then self:add_mark({ discriminator = "formula", start_byte = start_byte, end_byte = self.builder.built_byte_count, notation = "TeX", source = source, is_display = false })
	else
		self.context.inline_session.report_unread_content("a formula", "formulas", "the notation AsciiMath isn't supported, so its source is shown")
		self:add_mark({ discriminator = "code", start_byte = start_byte, end_byte = self.builder.built_byte_count })
	end
end

-- name:target[text], whose colon is at the position.
function AsciidocInlineParser:parse_macro(range, name, position)
	--: is(range, AsciidocRange); is(name, String); is(position, Number)
	--: returns(Optional(Number))
	local text, builder, context = range.range_text, self.builder, self.context
	local bracket_position = range.macro_target_end
	if bracket_position <= position then
		bracket_position = text:find("[%s%[%]]", position + 1) or #text + 1
		range.macro_target_end = bracket_position
	end
	if text:byte(bracket_position) ~= 91 or text:byte(position + 1) == 58 then return nil end
	local target = text:sub(position + 1, bracket_position - 1)
	local closing_position = nil --: is(closing_position, Optional(Number))
	if name:find("^footnote") then closing_position = self:find_footnote_end(range, bracket_position + 1) else closing_position = self:find_closing_bracket(range, bracket_position + 1) end
	if not closing_position then return nil end
	local first_position, last_position = bracket_position + 1, closing_position - 1
	local content, start_position = text:sub(first_position, last_position), position - #name
	self:flush_plain_text(range, start_position)
	local start_byte = builder.built_byte_count
	if name == "link" or name == "mailto" then
		self:add_link_text(range, first_position, last_position, target)
		self:add_link(start_byte, name == "mailto" and "mailto:" .. target or target)
	elseif name == "image" then
		local attributes = M.parse_element_attributes(content)
		local positional_values, named_values = attributes.positional_values, attributes.named_values
		local link, alternative_text = named_values.link, named_values.alt or positional_values[1] or ""
		if link and alternative_text == "" then alternative_text = target end
		self:add_replacement(range, start_position, alternative_text)
		self:add_mark({ discriminator = "image", start_byte = start_byte, end_byte = builder.built_byte_count, destination = M.get_image_destination(context, target, context.current_attribute_version), title = named_values.title, html_width = M.html_length_from_attribute(named_values.width or positional_values[2]), html_height = M.html_length_from_attribute(named_values.height or positional_values[3]) })
		if link then self:add_link(start_byte, link == "self" and target or link) end
	elseif name == "icon" then self:add_replacement(range, start_position, "[" .. target .. "]")
	elseif name == "xref" then self:add_cross_reference(range, start_position, target, first_position, last_position)
	elseif name == "kbd" then
		local keys = {} --: is(keys, List(String))
		for key in content:gsub("\\%]", "]"):gmatch("[^%s+,][^+,]*") do keys[#keys + 1] = line_based_markup.remove_trailing_space(key) end
		if content:find("%+$") then keys[#keys + 1] = "+" end
		self:add_replacement(range, first_position, table.concat(keys, "+"))
		self:add_mark({ discriminator = "code", start_byte = start_byte, end_byte = builder.built_byte_count })
	elseif name == "btn" then
		self:add_literal_text(range, first_position, last_position)
		self:add_mark({ discriminator = "style", start_byte = start_byte, end_byte = builder.built_byte_count, text_style = "strong" })
	elseif name == "menu" then
		self:add_replacement(range, start_position, target .. (content ~= "" and " › " .. content:gsub("%s+", " "):gsub("%s*>%s*", " › "):gsub("%s*,%s*", " › ") or ""))
		self:add_mark({ discriminator = "style", start_byte = start_byte, end_byte = builder.built_byte_count, text_style = "strong" })
	elseif name == "footnote" or name == "footnoteref" then
		local id = target
		if name == "footnoteref" then
			local comma_position = content:find(",", 1, true)
			id = content:sub(1, (comma_position or #content + 1) - 1)
			first_position = comma_position and first_position + comma_position or last_position + 1
		end
		if first_position > last_position then
			-- The footnote is shown once, and further references only name it.
			self:add_replacement(range, start_position, "[" .. id .. "]")
			self:add_mark({ discriminator = "style", start_byte = start_byte, end_byte = builder.built_byte_count, text_style = "raised" })
			if not context.footnote_ids[id] then context.inline_session.report_unread_content("a footnote", "footnotes", "the document doesn't contain them before their reference") end
			return closing_position + 1
		end
		if id ~= "" then context.footnote_ids[id] = true end
		-- The text gets a builder of its own, as it isn't in the text of this block.
		self.builder = line_based_markup.MarkedTextBuilder.new(builder.source_markup)
		self:parse_inner_range(range, first_position, last_position)
		local footnote_block = { discriminator = "paragraph", text = self.builder:get_built_text(), marks = self.builder.built_marks } --: is(footnote_block, documents.ParagraphBlock)
		self.builder = builder
		self:add_mark({ discriminator = "footnote", start_byte = start_byte, end_byte = start_byte, blocks = { footnote_block } })
	elseif name == "stem" or name == "latexmath" or name == "asciimath" then self:add_formula(range, name, first_position, last_position)
	elseif name == "pass" then
		if target:find("[qnma]") then self:parse_inner_range(range, first_position, last_position) else self:add_raw_text(range, first_position, last_position) end
	elseif name == "indexterm2" then self:parse_inner_range(range, first_position, last_position) end
	return closing_position + 1
end

function AsciidocInlineParser:parse_colon(range, position)
	--: is(range, AsciidocRange); is(position, Number)
	--: returns(Optional(Number))
	local text = range.range_text
	local name = text:sub(math.max(range.unparsed_range_position, position - MAX_MACRO_NAME_BYTES), position - 1):match("%a%w*$")
	if not name or is_word_character_before(text, position - #name) then return nil end
	if MACRO_NAMES[name] then return self:parse_macro(range, name, position) end
	return URL_SCHEMES[name] and self:parse_url(range, name, position) or nil
end

function AsciidocInlineParser:parse_at_sign(range, position)
	--: is(range, AsciidocRange); is(position, Number)
	--: returns(Optional(Number))
	local text = range.range_text
	local domain = text:match("^[%w][%w%-]*%.[%w%-.]*[%w]", position + 1)
	local name = text:sub(math.max(range.unparsed_range_position, position - MAX_EMAIL_NAME_BYTES), position - 1):match("[%w._%%+%-]+$")
	if not domain or not name or #domain > 255 then return nil end
	self:flush_plain_text(range, position - #name)
	local start_byte = self.builder.built_byte_count
	self.builder:add_markup_part(range.range_offset + position - #name, range.range_offset + position + #domain)
	self:add_link(start_byte, "mailto:" .. name .. "@" .. domain)
	return position + #domain + 1
end

-- A backslash before markup keeps it from being markup. Before anything else, it's an ordinary character.
function AsciidocInlineParser:parse_backslash(range, position)
	--: is(range, AsciidocRange); is(position, Number)
	--: returns(Optional(Number))
	local text, next_position = range.range_text, position + 1
	while text:byte(next_position) == 92 do next_position = next_position + 1 end
	local character = text:sub(next_position, next_position)
	local literal_length = 0
	if character:find("^[*_`#^~]$") then
		local quote = self:find_quote(range, next_position)
		literal_length = quote and #quote.quote_marker or 0
	elseif character == "{" then literal_length = text:find("^{[%w_][%w_%-]*}", next_position) and 1 or 0
	elseif character == "<" and text:byte(next_position + 1) == 60 or character == "(" and (text:byte(next_position + 1) == 40 or text:find("^%(%u%u?%)", next_position)) then literal_length = 3
	elseif character == "[" and text:byte(next_position + 1) == 91 then literal_length = 2
	elseif character == "-" and text:find("^%-[%->]", next_position) or character == "." and text:sub(next_position, next_position + 2) == "..." then literal_length = 3
	elseif character == "'" then literal_length = 1
	elseif character:find("%a") then
		local name = text:sub(next_position, next_position + MAX_MACRO_NAME_BYTES):match("^(%a%w*):")
		literal_length = name and (MACRO_NAMES[name] or URL_SCHEMES[name]) and #name + 1 or 0
	end
	if literal_length == 0 then return nil end
	self:flush_plain_text(range, position)
	range.unparsed_range_position = next_position
	return math.min(#text + 1, next_position + literal_length)
end

function AsciidocInlineParser:parse_range(range)
	--: is(range, AsciidocRange)
	--: returns()
	local text, position = range.range_text, 1
	while true do
		self.context.inline_session.pause_if_slice_is_over()
		local special_position = text:find("[\\\n*_`#^~+{%[<('\"&:@%-.=]", position)
		if not special_position then break end
		local character, next_position = text:sub(special_position, special_position), nil --: is(next_position, Optional(Number))
		if character:find("[*_`#^~]") then next_position = self:parse_quote(range, special_position, special_position, nil)
		elseif character == "\n" then next_position = self:parse_line_end(range, special_position)
		elseif character == ":" then next_position = self:parse_colon(range, special_position)
		elseif character == "[" then next_position = self:parse_opening_bracket(range, special_position)
		elseif character == "+" then next_position = self:parse_plus(range, special_position)
		elseif character == "{" then next_position = self:parse_character_attribute(range, special_position)
		elseif character == "<" then next_position = self:parse_less_than(range, special_position)
		elseif character == "(" then next_position = self:parse_parenthesis(range, special_position)
		elseif character == "'" or character == '"' then next_position = self:parse_quotation_mark(range, special_position)
		elseif character == "-" then next_position = self:parse_hyphen(range, special_position)
		elseif character == "@" then next_position = self:parse_at_sign(range, special_position)
		elseif character == "\\" then
			-- The character after the backslash isn't markup, but still to be added.
			local literal_end = self:parse_backslash(range, special_position)
			if literal_end then position = literal_end continue end
		else
			local replacement, length = nil, 2 --: is(replacement, Optional(String)); is(length, Number)
			if character == "=" and text:byte(special_position + 1) == 62 then replacement = "⇒"
			elseif character == "." and text:sub(special_position, special_position + 2) == "..." then replacement, length = "…", 3
			elseif character == "&" and text:find("^&#?%w+;", special_position) then
				local decoded_character, end_position = source_mapped_xml.decode_character_reference(text, special_position, true)
				if decoded_character and end_position then replacement, length = decoded_character, end_position - special_position end
			end
			if replacement then
				self:flush_plain_text(range, special_position)
				self:add_replacement(range, special_position, replacement)
				next_position = special_position + length
			end
		end
		if next_position then range.unparsed_range_position = next_position end
		-- Further markers belong to the same one.
		position = next_position or character:find("[*_`#+\\]") and text:match("^[*_`#+\\]+()", special_position) or special_position + 1
	end
	self:flush_plain_text(range, #text + 1)
end

-- Makes the anchors in a text the targets of references to them. All of them have to be known before a text with references is parsed.
function M.register_anchors(context, expanded_markup, text_block)
	--: is(context, AsciidocInlineContext); is(expanded_markup, JoinedMarkup); is(text_block, documents.TextBlock)
	--: returns()
	local markup, targets = expanded_markup.joined_text, context.reference_targets_by_id
	for _, parse in ipairs({ parse_anchor, parse_anchor_macro }) do
		local anchor_start = parse == parse_anchor and "[[" or "anchor:"
		local position = markup:find(anchor_start, 1, true)
		while position do
			context.inline_session.pause_if_slice_is_over()
			local anchor = parse(markup, position)
			if anchor and not targets[anchor.anchor_id] then
				local target = { target_text_block = text_block, reference_text = anchor.anchor_text } --: is(target, AsciidocTarget)
				targets[anchor.anchor_id] = target
			end
			position = markup:find(anchor_start, anchor and anchor.anchor_end or position + 1, true)
		end
	end
end

-- Returns the text, its marks and where it comes from. Attribute references have to be expanded before.
-- keeps_line_breaks: Otherwise, lines are joined.
function M.parse_inline_markup(context, expanded_markup, keeps_line_breaks)
	--: is(context, AsciidocInlineContext); is(expanded_markup, JoinedMarkup); is(keeps_line_breaks, Boolean)
	--: returns(String, List(Mark), line_based_markup.TextSourceMap)
	local parser = AsciidocInlineParser.new(context, expanded_markup, keeps_line_breaks)
	parser:parse_range({ range_text = expanded_markup.joined_text, range_offset = 0, range_depth = 0, unparsed_range_position = 1, missing_range_ends = {}, found_range_ends = {}, macro_target_end = 0 })
	return parser.builder:get_built_text(), parser.builder.built_marks, parser.builder.source_map
end

return M
