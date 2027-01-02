-- The tokenizer of the HTML standard (13.2.5): divides HTML into tags, text, comments and doctypes.
local character_references = require("pages.entities")
local utf8 = require("unicode.utf8")

local M = {}

-- How text is read, named after the states of the standard. In "rcdata", "rawtext" and "script_data", everything up to the end tag with
-- the name `appropriate_end_tag_name` is text. Only in "data" and "rcdata", character references are decoded.
--: TokenizerState = OneOf("data", "rcdata", "rawtext", "script_data", "plaintext")
-- "comment" also stands for processing instructions, and for invalid markup that the standard treats as a comment.
--: TokenType = OneOf("start_tag", "end_tag", "text", "comment", "doctype", "end_of_file")

-- Numeric character references from 0x80 to 0x9F mean characters of Windows-1252 (13.2.5.85).
local CODE_POINTS_BY_C1_CONTROL = { [0x80] = 0x20AC, [0x82] = 0x201A, [0x83] = 0x0192, [0x84] = 0x201E, [0x85] = 0x2026, [0x86] = 0x2020, [0x87] = 0x2021, [0x88] = 0x02C6, [0x89] = 0x2030,
	[0x8A] = 0x0160, [0x8B] = 0x2039, [0x8C] = 0x0152, [0x8E] = 0x017D, [0x91] = 0x2018, [0x92] = 0x2019, [0x93] = 0x201C, [0x94] = 0x201D, [0x95] = 0x2022, [0x96] = 0x2013,
	[0x97] = 0x2014, [0x98] = 0x02DC, [0x99] = 0x2122, [0x9A] = 0x0161, [0x9B] = 0x203A, [0x9C] = 0x0153, [0x9E] = 0x017E, [0x9F] = 0x0178 }
--: is(CODE_POINTS_BY_C1_CONTROL, Map(Number, Number))
local REPLACEMENT_CHARACTER = "\239\191\189"

-- The length of the longest character reference that is valid without a semicolon.
local MAX_LENGTH_WITHOUT_SEMICOLON = 0
for name in pairs(character_references) do
	if name:sub(-1) ~= ";" and #name > MAX_LENGTH_WITHOUT_SEMICOLON then MAX_LENGTH_WITHOUT_SEMICOLON = #name end
end

local function character_from_digits(digits, base)
	--: is(digits, String)
	--: returns(String)
	-- More than 8 significant digits are out of range in both bases.
	digits = digits:gsub("^0+", "")
	local code_point = #digits > 8 and 0x110000 or tonumber("0" .. digits, base) or 0
	code_point = CODE_POINTS_BY_C1_CONTROL[code_point] or code_point
	if code_point == 0 or code_point > 0x10FFFF or code_point >= 0xD800 and code_point < 0xE000 then return REPLACEMENT_CHARACTER end
	return utf8.encode_code_point(code_point)
end

-- Returns the characters of the reference that begins with the "&" at `position`, and the position after it. Returns nil if there is none.
local function match_character_reference(text, position, is_attribute)
	--: is(text, String); is(position, Number); is(is_attribute, Boolean)
	--: returns(Optional(String), Number)
	local digits = text:match("^&#(%d+)", position)
	if digits then
		local end_position = position + 2 + #digits
		return character_from_digits(digits, 10), text:sub(end_position, end_position) == ";" and end_position + 1 or end_position
	end
	local hex_digits = text:match("^&#[xX](%x+)", position)
	if hex_digits then
		local end_position = position + 3 + #hex_digits
		return character_from_digits(hex_digits, 16), text:sub(end_position, end_position) == ";" and end_position + 1 or end_position
	end
	local name = text:match("^%w+", position + 1)
	if not name then return nil, position end
	if text:sub(position + 1 + #name, position + 1 + #name) == ";" then
		local characters = character_references[name .. ";"]
		if characters then return characters, position + 2 + #name end
	end
	for length = math.min(#name, MAX_LENGTH_WITHOUT_SEMICOLON), 2, -1 do
		local characters = character_references[name:sub(1, length)]
		if characters then
			local end_position = position + 1 + length
			-- In a URL such as "?a=1&copy=2", "&copy" isn't a reference.
			if is_attribute and text:find("^[%w=]", end_position) then return nil, position end
			return characters, end_position
		end
	end
	return nil, position
end

local function decode_character_references(text, is_attribute)
	--: is(text, String); is(is_attribute, Boolean)
	--: returns(String)
	local position = text:find("&", 1, true)
	if not position then return text end
	local parts, start_position = {}, 1
	--: is(parts, List(String))
	while position do
		local characters, end_position = match_character_reference(text, position, is_attribute)
		if characters then
			parts[#parts + 1] = text:sub(start_position, position - 1)
			parts[#parts + 1] = characters
			start_position = end_position
		else end_position = position + 1 end
		position = text:find("&", end_position, true)
	end
	parts[#parts + 1] = text:sub(start_position)
	return table.concat(parts)
end

local Tokenizer = {}
Tokenizer.__index = Tokenizer

local function create_attributes()
	local attributes = {}
	--: is(attributes, Map(String, String))
	return attributes
end

-- Creates a tokenizer for a text in UTF-8.
-- The fields describe the token that `read_next_token` read last:
-- name: Of a tag or doctype, in lowercase.
-- text: Of a "text" token. In the state "data" it can contain U+0000. It's empty for "</>", which has no meaning in HTML.
-- attributes: Of a tag, by lowercase name. If a name is repeated, the first attribute counts.
-- start_byte: The offset of the token in the source, from 0.
-- public_identifier, system_identifier, is_force_quirks: Of a doctype. An identifier that is missing is "".
-- The caller sets these fields, which apply to the next token:
-- tokenizer_state, appropriate_end_tag_name: See TokenizerState.
-- is_cdata_allowed: Whether "<![CDATA[" begins a CDATA section, as in SVG and MathML, and not a comment.
function M.create_tokenizer(source)
	--: is(source, String)
	--: returns(Tokenizer)
	local self = setmetatable({ source = source, position = 1, token_type = "comment", name = "", text = "", attributes = create_attributes(), is_self_closing = false, start_byte = 0,
		tokenizer_state = "data", appropriate_end_tag_name = "", is_cdata_allowed = false, public_identifier = "", system_identifier = "", has_public_identifier = false, has_system_identifier = false, is_force_quirks = false,
		has_carriage_returns = source:find("\r", 1, true) ~= nil }, Tokenizer)
	--: is(self.tokenizer_state, TokenizerState)
	--: is(self.token_type, TokenType)
	--: is(self.name, String); is(self.appropriate_end_tag_name, String); is(self.text, String); is(self.public_identifier, String); is(self.system_identifier, String)
	return self
end

local function normalize_newlines(self, text)
	--: is(self, Tokenizer); is(text, String)
	--: returns(String)
	if not self.has_carriage_returns or not text:find("\r", 1, true) then return text end
	return (text:gsub("\r\n?", "\n"))
end

local function normalize_name(text)
	--: is(text, String)
	--: returns(String)
	if text:find("%z") then text = text:gsub("%z", REPLACEMENT_CHARACTER) end
	return text:lower()
end

-- Reads the rest of a tag after its name. Returns false if the source ends before the tag does.
local function read_attributes(self, position)
	--: is(self, Tokenizer); is(position, Number)
	--: returns(Boolean)
	local source, attributes = self.source, create_attributes()
	self.attributes, self.is_self_closing = attributes, false
	while true do
		local previous_position = position
		position = source:find("[^\t\n\f\r /]", position) or #source + 1
		local character = source:sub(position, position)
		if character == "" then
			self.position = position
			return false
		end
		if character == ">" then
			self.is_self_closing, self.position = position > previous_position and source:sub(position - 1, position - 1) == "/", position + 1
			return true
		end
		local name = source:match("^=?[^\t\n\f\r />=]*", position) or ""
		position = position + #name
		local value = ""
		local value_start = source:match("^[\t\n\f\r ]*=[\t\n\f\r ]*()", position)
		if type(value_start) == "number" then
			character = source:sub(value_start, value_start)
			if character == '"' or character == "'" then
				local value_end = source:find(character, value_start + 1, true)
				if not value_end then
					self.position = #source + 1
					return false
				end
				value, position = source:sub(value_start + 1, value_end - 1), value_end + 1
			else
				value = source:match("^[^\t\n\f\r >]*", value_start) or ""
				position = value_start + #value
			end
		end
		name = normalize_name(name)
		if not attributes[name] then
			if value:find("[&\r%z]") then value = decode_character_references(normalize_newlines(self, value):gsub("%z", REPLACEMENT_CHARACTER), true) end
			attributes[name] = value
		end
	end
end

local function read_comment(self, position)
	--: is(self, Tokenizer); is(position, Number)
	--: returns()
	local source = self.source
	local abrupt_end_position = source:match("^%-?>()", position)
	if type(abrupt_end_position) == "number" then self.position = abrupt_end_position else
		local _, end_position = source:find("%-%-!?>", position)
		self.position = (end_position or #source) + 1
	end
end

local function skip_to_tag_end(self, position)
	--: is(self, Tokenizer); is(position, Number)
	--: returns()
	self.position = (self.source:find(">", position, true) or #self.source) + 1
end

local function read_doctype(self, position)
	--: is(self, Tokenizer); is(position, Number)
	--: returns()
	local source = self.source
	self.token_type, self.name, self.public_identifier, self.system_identifier, self.has_public_identifier, self.has_system_identifier, self.is_force_quirks = "doctype", "", "", "", false, false, true
	position = source:find("[^\t\n\f\r ]", position) or #source + 1
	local name = source:match("^[^\t\n\f\r >]+", position) or ""
	self.name, position = normalize_name(name), position + #name
	position = source:find("[^\t\n\f\r ]", position) or #source + 1
	-- Returns a quoted identifier, the position after it, and whether its closing quotation mark is there. A ">" also ends an identifier.
	-- Returns nil if there is no quotation mark.
	local function read_identifier(search_position)
		--: is(search_position, Number)
		--: returns(Optional(String), Number, Boolean)
		local quote = source:match("^[\t\n\f\r ]*([\"'])", search_position)
		if not quote then return nil, search_position, true end
		local text_start = (source:find(quote, search_position, true) or search_position) + 1
		local text_end = source:find("[>" .. quote .. "]", text_start)
		local text = normalize_newlines(self, source:sub(text_start, (text_end or #source + 1) - 1)):gsub("%z", REPLACEMENT_CHARACTER)
		if not text_end then return text, #source + 1, false end
		if source:sub(text_end, text_end) == ">" then return text, text_end, false end
		return text, text_end + 1, true
	end
	if source:sub(position, position) == ">" then
		self.is_force_quirks, self.position = name == "", position + 1
		return
	end
	local keyword, is_terminated = source:sub(position, position + 5):lower(), true
	if keyword == "public" then
		local identifier = nil
		identifier, position, is_terminated = read_identifier(position + 6)
		if not identifier then return skip_to_tag_end(self, position) end
		self.public_identifier, self.has_public_identifier = identifier, true
		if not is_terminated then return skip_to_tag_end(self, position) end
		identifier, position, is_terminated = read_identifier(position)
		if identifier then self.system_identifier, self.has_system_identifier = identifier, true elseif not source:find("^[\t\n\f\r ]*>", position) then return skip_to_tag_end(self, position) end
	elseif keyword == "system" then
		local identifier = nil
		identifier, position, is_terminated = read_identifier(position + 6)
		if not identifier then return skip_to_tag_end(self, position) end
		self.system_identifier, self.has_system_identifier = identifier, true
	else return skip_to_tag_end(self, position) end
	-- Other text after the identifiers is ignored, but the doctype has to end.
	self.is_force_quirks = not is_terminated or not source:find("[^\t\n\f\r ]", position)
	skip_to_tag_end(self, position)
end

-- Reads the token that begins with the "<" at `position`. Returns false if this "<" is text.
local function read_markup(self, position)
	--: is(self, Tokenizer); is(position, Number)
	--: returns(Boolean)
	local source = self.source
	self.start_byte = position - 1
	local character = source:sub(position + 1, position + 1)
	if character:find("%a") then
		local name = source:match("^[^\t\n\f\r />]+", position + 1) or ""
		self.token_type, self.name = "start_tag", normalize_name(name)
		if not read_attributes(self, position + 1 + #name) then self.token_type = "end_of_file" end
	elseif character == "/" then
		local name = source:match("^%a[^\t\n\f\r />]*", position + 2)
		if name then
			self.token_type, self.name = "end_tag", normalize_name(name)
			if not read_attributes(self, position + 2 + #name) then self.token_type = "end_of_file" end
		elseif position + 1 == #source or source:sub(position + 2, position + 2) == ">" then return false
		else
			self.token_type = "comment"
			skip_to_tag_end(self, position + 2)
		end
	elseif character == "!" then
		self.token_type = "comment"
		if source:sub(position + 2, position + 3) == "--" then read_comment(self, position + 4)
		elseif source:sub(position + 2, position + 8):lower() == "doctype" then read_doctype(self, position + 9)
		elseif self.is_cdata_allowed and source:sub(position + 2, position + 8) == "[CDATA[" then
			local section_end = source:find("]]>", position + 9, true)
			self.token_type, self.text, self.position = "text", normalize_newlines(self, source:sub(position + 9, (section_end or #source + 1) - 1)), section_end and section_end + 3 or #source + 1
		else skip_to_tag_end(self, position + 2) end
	elseif character == "?" then
		self.token_type = "comment"
		skip_to_tag_end(self, position + 2)
	else return false end
	return true
end

-- Returns the position of the appropriate end tag, or the position after the source if there is none.
local function find_end_tag(self, position)
	--: is(self, Tokenizer); is(position, Number)
	--: returns(Number)
	local source, name = self.source, self.appropriate_end_tag_name
	local tag_position = source:find("</", position, true)
	while tag_position do
		if source:sub(tag_position + 2, tag_position + 1 + #name):lower() == name and source:find("^[\t\n\f\r />]", tag_position + 2 + #name) then return tag_position end
		tag_position = source:find("</", tag_position + 2, true)
	end
	return #source + 1
end

-- Like `find_end_tag`, for a script. Between "<!--" and "-->", a script can contain "<script>…</script>" (13.2.5.15 and the states after
-- it).
-- escape_level: 1 inside of such a comment, 2 inside of a script in it.
local function find_script_end_tag(self, position)
	--: is(self, Tokenizer); is(position, Number)
	--: returns(Number)
	local source, escape_level = self.source, 0
	local end_tag_text = "</" .. self.appropriate_end_tag_name
	while true do
		local match_position = source:find(escape_level == 0 and "<" or "[<%-]", position)
		if not match_position then return #source + 1 end
		position = match_position + 1
		if escape_level > 0 and source:sub(match_position, match_position + 2) == "-->" then escape_level, position = 0, match_position + 3
		elseif escape_level == 0 and source:sub(match_position, match_position + 3) == "<!--" then escape_level, position = 1, match_position + 2
		elseif source:sub(match_position, match_position + #end_tag_text - 1):lower() == end_tag_text and source:find("^[\t\n\f\r />]", match_position + #end_tag_text) then
			if escape_level < 2 then return match_position end
			escape_level = 1
		elseif escape_level == 1 and source:sub(match_position, match_position + 6):lower() == "<script" and source:find("^[\t\n\f\r />]", match_position + 7) then escape_level = 2 end
	end
end

-- Reads the next token and returns its type, which `token_type` has as well. After "end_of_file", it returns "end_of_file" again.
function Tokenizer:read_next_token()
	--: returns(TokenType)
	local source, start_position, state = self.source, self.position, self.tokenizer_state
	if start_position > #source then
		self.token_type, self.start_byte = "end_of_file", #source
		return self.token_type
	end
	if state == "data" then
		local markup_position = source:find("<", start_position, true)
		while markup_position do
			if markup_position == start_position then
				if read_markup(self, markup_position) then return self.token_type end
			elseif source:find("^<[%a!?]", markup_position) or source:find("^</[^>]", markup_position) then break end
			markup_position = source:find("<", markup_position + 1, true)
		end
		self.position = markup_position or #source + 1
	elseif state == "plaintext" then self.position = #source + 1
	else
		self.position = state == "script_data" and find_script_end_tag(self, start_position) or find_end_tag(self, start_position)
		if self.position == start_position then
			-- The end tag itself.
			read_markup(self, start_position)
			return self.token_type
		end
	end
	local text = normalize_newlines(self, source:sub(start_position, self.position - 1))
	if state ~= "data" and text:find("%z") then text = text:gsub("%z", REPLACEMENT_CHARACTER) end
	if state == "data" and text:find("</>", 1, true) then
		-- "</>" is ignored.
		local parts = {}
		--: is(parts, List(String))
		for part in (text .. "</>"):gmatch("(.-)</>") do parts[#parts + 1] = decode_character_references(part, false) end
		text = table.concat(parts)
	elseif state == "data" or state == "rcdata" then text = decode_character_references(text, false) end
	self.token_type, self.start_byte, self.text = "text", start_position - 1, text
	return self.token_type
end

M.CODE_POINTS_BY_C1_CONTROL = CODE_POINTS_BY_C1_CONTROL
return M
