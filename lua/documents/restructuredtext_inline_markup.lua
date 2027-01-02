-- Parses the inline markup of reStructuredText: https://docutils.sourceforge.io/docs/ref/rst/restructuredtext.html#inline-markup, and the
-- roles of Docutils and Sphinx (https://www.sphinx-doc.org/en/master/usage/restructuredtext/roles.html).
local document_parsing_session = require("documents.document_parsing_session")
local documents = require("documents.document")
local line_based_markup = require("documents.line_based_markup")

local M = {}

--: local Block = documents.DocumentBlock
--: local Mark = documents.InlineMark

-- The replacement of a substitution reference. substitution_image: Instead of the markup.
--: RstSubstitution = { substitution_markup = line_based_markup.JoinedMarkup, substitution_image = Optional(RstImage) }
--: RstImage = { image_destination = String, image_alternative_text = String, image_html_width = Optional(String), image_html_height = Optional(String), image_link = Optional(line_based_markup.JoinedMarkup) }
-- is_referenced: A reference shows the blocks.
--: RstFootnote = { footnote_label = String, footnote_blocks = List(Block), is_referenced = Boolean }
-- target_destination: nil if the target is the next text, which is target_block.
-- is_destination_a_name: The destination is the name of another target.
--: RstTarget = { target_destination = Optional(String), is_destination_a_name = Boolean, target_block = Optional(documents.TextBlock) }
-- A link that is resolved once the whole document was read, as its target can follow it.
-- reference_name: nil for an anonymous one. The anonymous ones lead to the anonymous targets in the order of reference_source_byte.
--: RstPendingLink = { pending_link_mark = documents.LinkMark, reference_name = Optional(String), reference_source_byte = Number }

-- What the parser of the document knows when it parses inline markup.
-- footnotes_by_label: In lower case. Also by their numbers.
-- unlabeled_footnotes: Those with [#] and, in symbol_footnotes, with [*], from the last to the first. References take them from the end.
-- substituted_byte_count: How much markup substitutions have added to the document so far.
-- base_roles: The roles that the document defines, and those that they are based on.
-- inline_text_block: The block whose markup is parsed.
--: RstInlineContext = {
--:   inline_parsing_session = document_parsing_session.DocumentParsingSession, substitutions = Map(String, RstSubstitution), footnotes_by_label = Map(String, RstFootnote), unlabeled_footnotes = List(RstFootnote), symbol_footnotes = List(RstFootnote), citations = Map(String, Boolean),
--:   base_roles = Map(String, String), pending_links = List(RstPendingLink), substituted_byte_count = Number, substitution_depth = Number, reference_targets = Map(String, RstTarget), inline_text_block = Optional(documents.TextBlock),
--: }

-- Substitutions can contain others, so a short document could become a very long one.
local MAX_SUBSTITUTED_BYTES = 2 ^ 18
local MAX_SUBSTITUTION_DEPTH = 10
local MAX_EMAIL_NAME_BYTES = 64
local MAX_ROLE_NAME_BYTES = 80
local MAX_SIMPLE_REFERENCE_NAME_BYTES = 200

local OPENING_CHARACTERS = {} --: is(OPENING_CHARACTERS, Set(String))
for character in ("' \" ( [ { < - / : “ ‘ « „ ‹ – — ¿ ¡ 「 『 （ 、 。 ， ： ； · …"):gmatch("%S+") do OPENING_CHARACTERS[character] = true end
local CLOSING_CHARACTERS = {} --: is(CLOSING_CHARACTERS, Set(String))
for character in ("' \" ) ] } > - / \\ : . , ; ! ? ” ’ » ‹ › – — … 」 』 ） 、 。 ， ： ； ！ ？ ·"):gmatch("%S+") do CLOSING_CHARACTERS[character] = true end
local CLOSING_QUOTE_BY_OPENING_QUOTE = { ["'"] = "'", ['"'] = '"', ["("] = ")", ["["] = "]", ["{"] = "}", ["<"] = ">", ["“"] = "”", ["‘"] = "’", ["«"] = "»" } --: is(CLOSING_QUOTE_BY_OPENING_QUOTE, Map(String, String))
-- Docutils knows all registered schemes. These are the common ones, so that a word before a colon doesn't become a link.
local URL_SCHEMES = { http = true, https = true, ftp = true, ftps = true, sftp = true, ssh = true, git = true, svn = true, file = true, irc = true, ircs = true, gopher = true, gemini = true, ldap = true, rsync = true, ws = true, wss = true } --: is(URL_SCHEMES, Set(String))

local TEXT_STYLE_BY_ROLE = {
	emphasis = "emphasized", strong = "strong", subscript = "lowered", sub = "lowered", superscript = "raised", sup = "raised", ["title-reference"] = "emphasized", title = "emphasized", t = "emphasized", dfn = "emphasized", guilabel = "strong", menuselection = "strong", program = "strong", command = "strong",
	manpage = "emphasized", newsgroup = "emphasized", del = "struck", strike = "struck", s = "struck", ins = "underlined", underline = "underlined", u = "underlined", mark = "highlighted", term = "emphasized",
} --: is(TEXT_STYLE_BY_ROLE, Map(String, documents.InlineStyle))
local CODE_ROLES = {} --: is(CODE_ROLES, Set(String))
for role in ("literal code file samp kbd mailheader makevar mimetype regexp option envvar token keyword confval func function mod module class meth method attr attribute exc exception data const obj object type macro struct union enum enumerator member var expr " ..
	"dir directive rst:dir rst:role role field tag command-line"):gmatch("%S+") do CODE_ROLES[role] = true end
-- Roles that show nothing.
local INVISIBLE_ROLES = { index = true } --: is(INVISIBLE_ROLES, Set(String))

-- block: nil if it isn't known yet.
function M.create_block_target(block)
	--: is(block, Optional(documents.TextBlock))
	--: returns(RstTarget)
	return { target_destination = nil, is_destination_a_name = false, target_block = block }
end

-- Names of targets are compared like this.
function M.normalize_reference_name(name)
	--: is(name, String)
	--: returns(String)
	return (name:gsub("%s+", " "):gsub("^ ", ""):gsub(" $", ""):lower())
end

-- A backslash before a whitespace character removes both, and before any other one only itself.
function M.remove_backslash_escapes(markup)
	--: is(markup, String)
	--: returns(String)
	return (markup:gsub("\\(.?)", function(character)
		--: is(character, String)
		return character:find("^%s$") and "" or character
	end))
end

local function get_character_at(text, position)
	--: is(text, String); is(position, Number)
	--: returns(String)
	return text:match("^[%z\1-\127\194-\244][\128-\191]*", position) or ""
end
local function get_character_before(text, position)
	--: is(text, String); is(position, Number)
	--: returns(String)
	local start_position = position - 1
	while start_position > 1 and start_position > position - 4 and text:find("^[\128-\191]", start_position) do start_position = start_position - 1 end
	return text:sub(math.max(1, start_position), position - 1)
end

-- The start-string begins at position and ends before content_position.
local function can_start_markup(markup, position, content_position)
	--: is(markup, String); is(position, Number); is(content_position, Number)
	--: returns(Boolean)
	local next_character, previous_character = get_character_at(markup, content_position), get_character_before(markup, position)
	if next_character == "" or next_character:find("^%s$") then return false end
	if previous_character ~= "" and not previous_character:find("^%s$") and not OPENING_CHARACTERS[previous_character] then return false end
	return CLOSING_QUOTE_BY_OPENING_QUOTE[previous_character] ~= next_character
end
local function can_follow_markup(markup, position)
	--: is(markup, String); is(position, Number)
	--: returns(Boolean)
	local next_character = get_character_at(markup, position)
	return next_character == "" or next_character:find("^%s$") ~= nil or CLOSING_CHARACTERS[next_character] == true
end
local function is_escaped(markup, position)
	--: is(markup, String); is(position, Number)
	--: returns(Boolean)
	local backslash_position = position - 1
	while backslash_position >= 1 and markup:byte(backslash_position) == 92 do backslash_position = backslash_position - 1 end
	return (position - 1 - backslash_position) % 2 == 1
end

-- Returns the name of the role at this position, such as ref for ":ref:".
local function find_role(markup, position)
	--: is(markup, String); is(position, Number)
	--: returns(Optional(String))
	return markup:sub(position, position + MAX_ROLE_NAME_BYTES + 1):match("^:([%w][%w%-_.:+]*):")
end

local RstInlineParser = {}
RstInlineParser.__index = RstInlineParser

function RstInlineParser.new(context, joined_markup)
	--: is(context, RstInlineContext); is(joined_markup, line_based_markup.JoinedMarkup)
	local missing_ends = {} --: is(missing_ends, Set(String))
	return setmetatable({ inline_context = context, parsed_markup = joined_markup.joined_text, text_builder = line_based_markup.MarkedTextBuilder.new(joined_markup), missing_ends = missing_ends, unparsed_position = 1 }, RstInlineParser)
end

-- Adds the text without markup that precedes this position.
function RstInlineParser:flush_plain_text(position)
	--: is(position, Number)
	--: returns()
	if position > self.unparsed_position then self.text_builder:add_markup_part(self.unparsed_position, position - 1) end
	self.unparsed_position = math.max(position, self.unparsed_position)
end

-- Returns where the end-string begins. Once there is none, there is none for any later start-string either.
function RstInlineParser:find_markup_end(end_string, content_position, ignores_backslashes)
	--: is(end_string, String); is(content_position, Number); is(ignores_backslashes, Boolean)
	--: returns(Optional(Number))
	if self.missing_ends[end_string] then return nil end
	local markup, position = self.parsed_markup, content_position + 1
	while true do
		local end_position = markup:find(end_string, position, true)
		if not end_position then
			self.missing_ends[end_string] = true
			return nil
		end
		self.inline_context.inline_parsing_session.pause_if_slice_is_over()
		local following_position = end_position + #end_string
		if not markup:find("^%s", end_position - 1) and (ignores_backslashes or not is_escaped(markup, end_position)) then
			local suffix = (end_string == "`" or end_string == "|") and markup:match("^__?", following_position) or ""
			local role = end_string == "`" and find_role(markup, following_position)
			if can_follow_markup(markup, following_position + (role and #role + 2 or #suffix)) then return end_position end
		end
		position = end_position + 1
	end
end

-- Returns false if the document has too many parts. The text is still shown then.
function RstInlineParser:add_mark(mark)
	--: is(mark, Mark)
	--: returns(Boolean)
	if not self.inline_context.inline_parsing_session.count_document_parts(1) then return false end
	self.text_builder:add_built_mark(mark)
	return true
end

-- Adds the markup as text, without backslashes. Lines are joined.
function RstInlineParser:add_unescaped_markup(first_position, last_position, keeps_backslashes)
	--: is(first_position, Number); is(last_position, Number); is(keeps_backslashes, Boolean)
	--: returns()
	-- Only this part is searched, as the whole text can be long.
	local markup, position, content = self.parsed_markup, first_position, self.parsed_markup:sub(first_position, last_position)
	while position <= last_position do
		local special_position = (content:find(keeps_backslashes and "\n" or "[\\\n]", position - first_position + 1) or last_position - first_position + 2) + first_position - 1
		if special_position > position then self.text_builder:add_markup_part(position, special_position - 1) end
		if special_position > last_position then return end
		if markup:byte(special_position) == 10 then
			self.text_builder:add_replacement_text(" ", special_position)
			position = special_position + 1
		else
			local character = get_character_at(markup, special_position + 1)
			if special_position < last_position and not character:find("^%s$") then self.text_builder:add_markup_part(special_position + 1, math.min(last_position, special_position + #character)) end
			position = special_position + 1 + #character
		end
	end
end

-- Adds a link whose target is found later. reference_name: nil for an anonymous reference.
function RstInlineParser:add_pending_link(start_byte, reference_name)
	--: is(start_byte, Number); is(reference_name, Optional(String))
	--: returns()
	local link_mark = { discriminator = "link", start_byte = start_byte, end_byte = self.text_builder.built_byte_count, destination = "", title = nil } --: is(link_mark, documents.LinkMark)
	if link_mark.end_byte == start_byte or not self:add_mark(link_mark) then return end
	local pending_links = self.inline_context.pending_links
	local pending_link = { pending_link_mark = link_mark, reference_name = reference_name and M.normalize_reference_name(reference_name), reference_source_byte = (self.text_builder.source_markup.joined_line_source_bytes[1] or 0) + self.unparsed_position } --: is(pending_link, RstPendingLink)
	pending_links[#pending_links + 1] = pending_link
end
function RstInlineParser:add_link(start_byte, destination)
	--: is(start_byte, Number); is(destination, String)
	--: returns()
	self:add_mark({ discriminator = "link", start_byte = start_byte, end_byte = self.text_builder.built_byte_count, destination = destination, title = nil })
end

-- Returns the last position before "<target>" at the end of a text such as "title <target>", and the target.
local function split_title_and_target(content)
	--: is(content, String)
	--: returns(Optional(Number), String)
	if content:sub(-1) ~= ">" or is_escaped(content, #content) then return nil, content end
	local opening_position = #content
	while opening_position > 1 and content:byte(opening_position) ~= 60 do opening_position = opening_position - 1 end
	if content:byte(opening_position) ~= 60 or opening_position > 1 and not content:find("^%s", opening_position - 1) then return nil, content end
	local title_end = opening_position - 1
	while title_end > 0 and content:find("^%s", title_end) do title_end = title_end - 1 end
	return title_end, content:sub(opening_position + 1, -2)
end

-- `text <target>`_ and `text`_.
function RstInlineParser:add_phrase_reference(first_position, last_position, is_anonymous)
	--: is(first_position, Number); is(last_position, Number); is(is_anonymous, Boolean)
	--: returns()
	local content, start_byte, context = self.parsed_markup:sub(first_position, last_position), self.text_builder.built_byte_count, self.inline_context
	local title_end, target = split_title_and_target(content)
	if not title_end then
		self:add_unescaped_markup(first_position, last_position, false)
		return self:add_pending_link(start_byte, not is_anonymous and M.remove_backslash_escapes(content) or nil)
	end
	local is_alias = target:sub(-1) == "_" and not is_escaped(target, #target)
	local destination = is_alias and target:sub(1, -2) or M.remove_backslash_escapes((target:gsub("%s+", "")))
	if title_end > 0 then self:add_unescaped_markup(first_position, first_position + title_end - 1, false) else self.text_builder:add_replacement_text(destination, first_position) end
	if is_alias then return self:add_pending_link(start_byte, M.remove_backslash_escapes(destination)) end
	self:add_link(start_byte, destination)
	local name = M.normalize_reference_name(M.remove_backslash_escapes(content:sub(1, title_end)))
	local reference_target = { target_destination = destination, is_destination_a_name = false, target_block = nil } --: is(reference_target, RstTarget)
	if not is_anonymous and name ~= "" then context.reference_targets[name] = context.reference_targets[name] or reference_target end
end

function RstInlineParser:add_image(image, position)
	--: is(image, RstImage); is(position, Number)
	--: returns()
	local start_byte = self.text_builder.built_byte_count
	self.text_builder:add_replacement_text(image.image_alternative_text ~= "" and image.image_alternative_text or image.image_link and image.image_destination or "", position)
	self:add_mark({ discriminator = "image", start_byte = start_byte, end_byte = self.text_builder.built_byte_count, destination = image.image_destination, title = nil, html_width = image.image_html_width, html_height = image.image_html_height })
	local image_link = image.image_link
	if not image_link then return end
	local reference_name = image_link.joined_text:match("^`(.*)`_$") or image_link.joined_text:match("^([^%s/:]*[^%s/:_])_$")
	if reference_name then return self:add_pending_link(start_byte, M.remove_backslash_escapes(reference_name)) end
	self:add_link(start_byte, M.remove_backslash_escapes((image_link.joined_text:gsub("%s+", ""))))
end

-- Returns false if there is no such substitution, or it's too long.
function RstInlineParser:add_substitution(name, position)
	--: is(name, String); is(position, Number)
	--: returns(Boolean)
	local context = self.inline_context
	local substitution = context.substitutions[name] or context.substitutions[M.normalize_reference_name(name)]
	local session = context.inline_parsing_session
	if not substitution then
		session.report_unread_content("a substitution", "substitutions", "the document doesn't define it")
		return false
	end
	local image = substitution.substitution_image
	if image then
		self:add_image(image, position)
		return true
	end
	if context.substitution_depth >= MAX_SUBSTITUTION_DEPTH or context.substituted_byte_count > MAX_SUBSTITUTED_BYTES then
		session.report_unread_content("a substitution", "substitutions", "they are nested too deeply or too long")
		return false
	end
	context.substituted_byte_count, context.substitution_depth = context.substituted_byte_count + #substitution.substitution_markup.joined_text + 1, context.substitution_depth + 1
	local text, marks = M.parse_inline_markup(context, substitution.substitution_markup)
	context.substitution_depth = context.substitution_depth - 1
	local start_byte = self.text_builder.built_byte_count
	self.text_builder:add_replacement_text(text, position)
	for _, mark in ipairs(marks) do
		mark.start_byte, mark.end_byte = mark.start_byte + start_byte, mark.end_byte + start_byte
		self.text_builder:add_built_mark(mark)
	end
	return true
end

-- `text` with a role.
function RstInlineParser:add_interpreted_text(role, first_position, last_position)
	--: is(role, String); is(first_position, Number); is(last_position, Number)
	--: returns()
	local context, builder = self.inline_context, self.text_builder
	local content, start_byte, session = self.parsed_markup:sub(first_position, last_position), builder.built_byte_count, context.inline_parsing_session
	local base_role, remaining_steps = context.base_roles[role], 10
	while base_role and remaining_steps > 0 do role, base_role, remaining_steps = base_role, context.base_roles[base_role], remaining_steps - 1 end
	role = role:lower()
	-- Such as "py:func". The domain doesn't matter for how it's shown.
	local unqualified_role = role:match("([^:]+)$") or role
	local style = TEXT_STYLE_BY_ROLE[unqualified_role]
	if INVISIBLE_ROLES[unqualified_role] then return end
	if unqualified_role == "math" then
		-- Backslashes belong to TeX here.
		builder:add_replacement_text((content:gsub("\n", " ")), first_position)
		self:add_mark({ discriminator = "formula", start_byte = start_byte, end_byte = builder.built_byte_count, notation = "TeX", source = content, is_display = false })
		return
	end
	local title_end, target = split_title_and_target(content)
	target = M.remove_backslash_escapes(target)
	if unqualified_role == "ref" or unqualified_role == "numref" or unqualified_role == "any" or unqualified_role == "doc" or unqualified_role == "download" then
		local is_file = unqualified_role == "doc" or unqualified_role == "download"
		if title_end and title_end > 0 then self:add_unescaped_markup(first_position, first_position + title_end - 1, false)
		else
			local reference_target = not is_file and context.reference_targets[M.normalize_reference_name(target)] or nil
			local heading = reference_target and reference_target.target_block
			builder:add_replacement_text(heading and heading.discriminator == "heading" and heading.text ~= "" and heading.text or target, first_position)
		end
		if is_file then self:add_link(start_byte, unqualified_role == "doc" and target .. ".rst" or target) else self:add_pending_link(start_byte, target) end
	elseif unqualified_role == "rfc" or unqualified_role == "rfc-reference" or unqualified_role == "pep" or unqualified_role == "pep-reference" then
		local is_rfc, number, section = unqualified_role:sub(1, 3) == "rfc", target:match("^(%d+)(.*)$")
		if title_end and title_end > 0 then self:add_unescaped_markup(first_position, first_position + title_end - 1, false) else builder:add_replacement_text((is_rfc and "RFC " or "PEP ") .. target, first_position) end
		if number then self:add_link(start_byte, is_rfc and "https://www.rfc-editor.org/rfc/rfc" .. number .. (section or "") or ("https://peps.python.org/pep-%04d/"):format(tonumber(number) or 0) .. (section or "")) end
	elseif CODE_ROLES[unqualified_role] then
		if title_end and title_end > 0 then self:add_unescaped_markup(first_position, first_position + title_end - 1, false)
		else
			local shown_name = target:gsub("^!", "")
			-- "~" only shows the last part of the name.
			if shown_name:sub(1, 1) == "~" then shown_name = shown_name:match("([^.]+)$") or shown_name end
			builder:add_replacement_text((shown_name:gsub("\n", " ")), first_position)
		end
		self:add_mark({ discriminator = "code", start_byte = start_byte, end_byte = builder.built_byte_count })
	else
		if title_end and title_end > 0 and unqualified_role == "term" then self:add_unescaped_markup(first_position, first_position + title_end - 1, false) else self:add_unescaped_markup(first_position, last_position, false) end
		if style then self:add_mark({ discriminator = "style", start_byte = start_byte, end_byte = builder.built_byte_count, text_style = style })
		elseif unqualified_role ~= "abbr" and unqualified_role ~= "abbreviation" and unqualified_role ~= "ac" and unqualified_role ~= "acronym" and unqualified_role ~= "inline" then session.report_unread_content("the meaning of a text", "meanings of texts", "the role isn't supported") end
	end
end

function RstInlineParser:add_footnote_reference(label, position)
	--: is(label, String); is(position, Number)
	--: returns()
	local context, footnote, builder = self.inline_context, nil, self.text_builder --: is(footnote, Optional(RstFootnote))
	if label == "#" or label == "*" then footnote = table.remove(label == "#" and context.unlabeled_footnotes or context.symbol_footnotes) else footnote = context.footnotes_by_label[label:lower()] end
	local start_byte = builder.built_byte_count
	if footnote and not footnote.is_referenced then
		footnote.is_referenced = self:add_mark({ discriminator = "footnote", start_byte = start_byte, end_byte = start_byte, blocks = footnote.footnote_blocks })
		return
	end
	builder:add_replacement_text("[" .. label .. "]", position)
	if context.citations[M.normalize_reference_name(label)] then return self:add_pending_link(start_byte, label) end
	-- The footnote is shown once, and further references only name it.
	if footnote then self:add_mark({ discriminator = "style", start_byte = start_byte, end_byte = builder.built_byte_count, text_style = "raised" }) return end
	context.inline_parsing_session.report_unread_content("a footnote", "footnotes", "the document doesn't contain them")
end

-- Each of these functions parses the markup that can begin at the position. They return the position after it, or nil if there is none.

function RstInlineParser:parse_asterisk(position)
	--: is(position, Number)
	--: returns(Optional(Number))
	local markup = self.parsed_markup
	local marker = markup:sub(position, position + 1) == "**" and "**" or "*"
	if not can_start_markup(markup, position, position + #marker) then return nil end
	local end_position = self:find_markup_end(marker, position + #marker, false)
	if not end_position then return nil end
	self:flush_plain_text(position)
	local start_byte = self.text_builder.built_byte_count
	self:add_unescaped_markup(position + #marker, end_position - 1, false)
	self:add_mark({ discriminator = "style", start_byte = start_byte, end_byte = self.text_builder.built_byte_count, text_style = marker == "*" and "emphasized" or "strong" })
	return end_position + #marker
end

-- role: Precedes the text.
function RstInlineParser:parse_backquote(position, role)
	--: is(position, Number); is(role, Optional(String))
	--: returns(Optional(Number))
	local markup = self.parsed_markup
	local start_position = role and position - #role - 2 or position
	if not role and markup:sub(position, position + 1) == "``" then
		if not can_start_markup(markup, position, position + 2) then return nil end
		local end_position = self:find_markup_end("``", position + 2, true)
		if not end_position then return nil end
		self:flush_plain_text(position)
		local start_byte = self.text_builder.built_byte_count
		self:add_unescaped_markup(position + 2, end_position - 1, true)
		self:add_mark({ discriminator = "code", start_byte = start_byte, end_byte = self.text_builder.built_byte_count })
		return end_position + 2
	end
	if not can_start_markup(markup, start_position, position + 1) then return nil end
	local end_position = self:find_markup_end("`", position + 1, false)
	if not end_position then return nil end
	self:flush_plain_text(start_position)
	local suffix = not role and markup:match("^__?", end_position + 1)
	if suffix then
		self:add_phrase_reference(position + 1, end_position - 1, suffix == "__")
		return end_position + 1 + #suffix
	end
	local role_suffix = not role and find_role(markup, end_position + 1) or nil
	self:add_interpreted_text(role or role_suffix or self.inline_context.base_roles[""] or "title-reference", position + 1, end_position - 1)
	return end_position + 1 + (role_suffix and #role_suffix + 2 or 0)
end

function RstInlineParser:parse_vertical_bar(position)
	--: is(position, Number)
	--: returns(Optional(Number))
	local markup = self.parsed_markup
	if not can_start_markup(markup, position, position + 1) then return nil end
	local end_position = self:find_markup_end("|", position + 1, false)
	if not end_position then return nil end
	local name = markup:sub(position + 1, end_position - 1)
	self:flush_plain_text(position)
	local start_byte = self.text_builder.built_byte_count
	if not self:add_substitution(name, position) then
		self:add_unescaped_markup(position, end_position, false)
		self:add_mark({ discriminator = "placeholder", start_byte = start_byte, end_byte = self.text_builder.built_byte_count, placeholder = "|" .. name .. "|" })
	end
	local suffix = markup:match("^__?", end_position + 1) or ""
	if suffix ~= "" then self:add_pending_link(start_byte, suffix == "_" and M.remove_backslash_escapes(name) or nil) end
	return end_position + 1 + #suffix
end

function RstInlineParser:parse_underscore(position)
	--: is(position, Number)
	--: returns(Optional(Number))
	local markup = self.parsed_markup
	if markup:byte(position + 1) == 96 and can_start_markup(markup, position, position + 2) then
		-- _`target`
		local end_position = self:find_markup_end("`", position + 2, false)
		if not end_position then return nil end
		self:flush_plain_text(position)
		self:add_unescaped_markup(position + 2, end_position - 1, false)
		local name, targets = M.normalize_reference_name(M.remove_backslash_escapes(markup:sub(position + 2, end_position - 1))), self.inline_context.reference_targets
		targets[name] = targets[name] or M.create_block_target(self.inline_context.inline_text_block)
		return end_position + 1
	end
	-- name_ and name__
	local suffix = markup:match("^__?", position) or "_"
	if not can_follow_markup(markup, position + #suffix) then return nil end
	local name_start = position
	while name_start > self.unparsed_position and position - name_start <= MAX_SIMPLE_REFERENCE_NAME_BYTES and markup:find("^[%w\128-\255%-_.:+]", name_start - 1) do name_start = name_start - 1 end
	if position - name_start > MAX_SIMPLE_REFERENCE_NAME_BYTES then return nil end
	local name = markup:sub(name_start, position - 1)
	-- A name can't begin or end with punctuation, or have two punctuation characters in a row.
	local punctuation_end = 0
	for end_position in name:gmatch("[%-_.:+][%-_.:+]+()") do if type(end_position) == "number" then punctuation_end = end_position - 1 end end
	name = name:sub(punctuation_end + 1):gsub("^[%-_.:+]", "")
	if name == "" or name:find("[%-_.:+]$") then return nil end
	name_start = position - #name
	if not can_start_markup(markup, name_start, name_start) then return nil end
	self:flush_plain_text(name_start)
	local start_byte = self.text_builder.built_byte_count
	self.text_builder:add_markup_part(name_start, position - 1)
	self:add_pending_link(start_byte, suffix == "_" and name or nil)
	return position + #suffix
end

-- [label]_
function RstInlineParser:parse_bracket(position)
	--: is(position, Number)
	--: returns(Optional(Number))
	local markup = self.parsed_markup
	local label, next_position = markup:match("^%[([#*]?[%w\128-\255%-_.:+]*)%]_()", position)
	if not label or label == "" or type(next_position) ~= "number" or not can_follow_markup(markup, next_position) then return nil end
	self:flush_plain_text(position)
	self:add_footnote_reference(label:gsub("^#(.+)$", "%1"), position)
	return next_position
end

function RstInlineParser:parse_colon(position)
	--: is(position, Number)
	--: returns(Optional(Number))
	local markup = self.parsed_markup
	local role = find_role(markup, position)
	if role and markup:byte(position + #role + 2) == 96 then
		local next_position = self:parse_backquote(position + #role + 2, role)
		if next_position then return next_position end
	end
	local is_mail = markup:sub(math.max(1, position - 6), position - 1):lower() == "mailto"
	if not is_mail and markup:sub(position + 1, position + 2) ~= "//" then return nil end
	local scheme = markup:sub(math.max(self.unparsed_position, position - 8), position - 1):match("%a+$")
	if not scheme or not is_mail and not URL_SCHEMES[scheme:lower()] then return nil end
	local start_position = position - #scheme
	local url_rest = markup:match("^[^%s<>\"`{}|\\^]+", position) or ""
	local url_end, has_parenthesis, has_bracket = position + #url_rest - 1, url_rest:find("(", 1, true) ~= nil, url_rest:find("[", 1, true) ~= nil
	-- Punctuation at the end belongs to the sentence, and so does a closing parenthesis without an opening one.
	while url_end > position do
		local last_character = markup:sub(url_end, url_end)
		if last_character:find("[.,;:!?'*]") or last_character == ")" and not has_parenthesis or last_character == "]" and not has_bracket then url_end = url_end - 1 else break end
	end
	if url_end <= position + (is_mail and 0 or 2) then return nil end
	self:flush_plain_text(start_position)
	local start_byte = self.text_builder.built_byte_count
	self.text_builder:add_markup_part(start_position, url_end)
	self:add_link(start_byte, markup:sub(start_position, url_end))
	return url_end + 1
end

function RstInlineParser:parse_at_sign(position)
	--: is(position, Number)
	--: returns(Optional(Number))
	local markup = self.parsed_markup
	local domain = markup:match("^[%w][%w%-]*%.[%w%-.]*[%w]", position + 1)
	local name = markup:sub(math.max(self.unparsed_position, position - MAX_EMAIL_NAME_BYTES), position - 1):match("[%w._%%+%-]+$")
	if not domain or not name or #domain > 255 then return nil end
	self:flush_plain_text(position - #name)
	local start_byte = self.text_builder.built_byte_count
	self.text_builder:add_markup_part(position - #name, position + #domain)
	self:add_link(start_byte, "mailto:" .. name .. "@" .. domain)
	return position + #domain + 1
end

function RstInlineParser:parse()
	--: returns(String, List(Mark), line_based_markup.TextSourceMap)
	local markup, position = self.parsed_markup, 1
	while true do
		self.inline_context.inline_parsing_session.pause_if_slice_is_over()
		local special_position = markup:find("[\\\n*`|_%[:@]", position)
		if not special_position then break end
		local byte, next_position = markup:byte(special_position), nil --: is(next_position, Optional(Number))
		if byte == 10 then
			self:flush_plain_text(special_position)
			self.text_builder:add_replacement_text(" ", special_position)
			next_position = special_position + 1
		elseif byte == 92 then
			local character = get_character_at(markup, special_position + 1)
			self:flush_plain_text(special_position)
			if character == "" then self.text_builder:add_markup_part(special_position, special_position) elseif not character:find("^%s$") then self.text_builder:add_markup_part(special_position + 1, special_position + #character) end
			next_position = special_position + 1 + #character
		elseif byte == 42 then next_position = self:parse_asterisk(special_position)
		elseif byte == 96 then next_position = self:parse_backquote(special_position, nil)
		elseif byte == 124 then next_position = self:parse_vertical_bar(special_position)
		elseif byte == 95 then next_position = self:parse_underscore(special_position)
		elseif byte == 91 then next_position = self:parse_bracket(special_position)
		elseif byte == 58 then next_position = self:parse_colon(special_position)
		else next_position = self:parse_at_sign(special_position) end
		if next_position then self.unparsed_position = next_position end
		-- Further asterisks and backquotes belong to the same start-string.
		position = next_position or markup:match("^[*`]+()", special_position) or special_position + 1
	end
	self:flush_plain_text(#markup + 1)
	return self.text_builder:get_built_text(), self.text_builder.built_marks, self.text_builder.source_map
end

-- Returns the text, its marks and where it comes from.
function M.parse_inline_markup(context, joined_markup)
	--: is(context, RstInlineContext); is(joined_markup, line_based_markup.JoinedMarkup)
	--: returns(String, List(Mark), line_based_markup.TextSourceMap)
	return RstInlineParser.new(context, joined_markup):parse()
end

return M
