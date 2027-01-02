-- The strings in the source code of Ren'Py's scripts: where they are, and what they mean. Ren'Py's own statements and Python code have different rules for that.
local utf8 = require("unicode.utf8")

local M = {}

-- literal_start_byte, literal_end_byte: From 0, the first one with the prefix, and the one behind the closing quotes. quote_characters: One or three.
-- containing_line_index: In which of the lines it begins.
--: RenpyStringLiteral = { literal_start_byte = Number, literal_end_byte = Number, literal_prefix = String, quote_characters = String, containing_line_index = Number }
-- A logical line, which goes on over line breaks in brackets and strings. line_source: Without comments. preceding_comment: The text behind "#" in the line before, if
-- that is only a comment. string_literals: Those that begin in the line.
--: RenpySourceLine = { script_line_number = Number, script_line_start_byte = Number, script_line_end_byte = Number, script_line_indentation = Number, preceding_comment = Optional(String), line_string_literals = List(RenpyStringLiteral), code_without_comments = String }

-- Patterns that could begin or end anywhere in a run of whitespace take quadratic time, and these files come from strangers.
function M.trim_whitespace(text)
	--: is(text, String)
	--: returns(String)
	local first_position, last_position = text:find("%S"), #text
	if not first_position then return "" end
	while text:find("^%s", last_position) do last_position = last_position - 1 end
	return text:sub(first_position, last_position)
end

local LETTERS_OF_PREFIXES = "[rRuUbBfF]"

-- Returns the logical lines that aren't empty. Raises an error for the user if a string or bracket isn't closed. pause(): Called at least every few milliseconds.
function M.split_renpy_source(source, pause)
	--: is(source, String); is(pause, Function({}, {}))
	--: returns(List(RenpySourceLine))
	local lines, position, line_number, source_length = {}, 1, 1, #source
	--: is(lines, List(RenpySourceLine))
	if source:sub(1, 3) == "\239\187\191" then position = 4 end
	local line_start, line_start_number, depth = position, 1, 0
	local literals, code_parts, part_start = {}, {}, position --: is(literals, List(RenpyStringLiteral)); is(code_parts, List(String))
	local comment_line, comment_text = 0, nil --: is(comment_text, Optional(String))
	local found_count = 0
	local function finish_line(end_position)
		--: is(end_position, Number)
		--: returns()
		code_parts[#code_parts + 1] = source:sub(part_start, end_position - 1)
		local code = table.concat(code_parts)
		if code:find("%S") then
			lines[#lines + 1] = { script_line_number = line_start_number, script_line_start_byte = line_start - 1, script_line_end_byte = end_position - 1, script_line_indentation = #(code:match("^ *") or ""), preceding_comment = comment_line == line_start_number - 1 and comment_text or nil, line_string_literals = literals, code_without_comments = code }
			comment_text = nil
		end
		literals, code_parts = {}, {}
	end
	while true do
		local found_position = source:find("[\n#\"'`()%[%]{}\\]", position)
		if not found_position then break end
		found_count = found_count + 1
		if found_count % 1024 == 0 then pause() end
		local character = source:sub(found_position, found_position)
		position = found_position + 1
		if character == "\n" then
			if depth == 0 then
				finish_line(found_position)
				line_start, part_start, line_start_number = position, position, line_number + 1
			end
			line_number = line_number + 1
		elseif character == "#" then
			local comment_end = source:find("\n", found_position, true) or source_length + 1
			if depth == 0 and not source:sub(line_start, found_position - 1):find("%S") then comment_line, comment_text = line_number, source:sub(position, comment_end - 1):gsub("\r$", "") end
			code_parts[#code_parts + 1] = source:sub(part_start, found_position - 1)
			part_start, position = comment_end, comment_end
		elseif character == "\\" then
			-- The line goes on.
			local break_end = source:match("^\r?\n()", position)
			if break_end then position, line_number = tonumber(break_end) or position, line_number + 1 end
		elseif character == "(" or character == "[" or character == "{" then
			depth = depth + 1
		elseif character == ")" or character == "]" or character == "}" then
			if depth == 0 then error(("line %d: a closing bracket has no opening one"):format(line_number), 0) end
			depth = depth - 1
		else
			local literal_line_number, quotes = line_number, source:sub(found_position, found_position + 2) == character:rep(3) and character:rep(3) or character
			local prefix_start = found_position
			while prefix_start > line_start and found_position - prefix_start < 2 and source:find("^" .. LETTERS_OF_PREFIXES, prefix_start - 1) do prefix_start = prefix_start - 1 end
			-- These letters can also be the end of a word.
			if prefix_start > 1 and source:find("^[%w_\128-\255]", prefix_start - 1) then prefix_start = found_position end
			-- In the braces of an f-string, there can be any code, also with the same quotes.
			local is_formatted, brace_depth = source:sub(prefix_start, found_position - 1):find("[fF]") ~= nil, 0
			local search_position, literal_end = found_position + #quotes, nil --: is(literal_end, Optional(Number))
			while not literal_end do
				local special_position = source:find(is_formatted and "[{}\\\n" .. character .. "]" or "[\\\n" .. character .. "]", search_position)
				if not special_position then error(("line %d: a string isn't closed"):format(literal_line_number), 0) end
				local special = source:sub(special_position, special_position)
				if special == "\n" then
					line_number, search_position = line_number + 1, special_position + 1
				elseif special == "\\" then
					-- What is escaped can't end the string. A line break is still counted.
					search_position = source:find("^\n", special_position + 1) and special_position + 1 or special_position + 2
				elseif special == "{" or special == "}" then
					if brace_depth == 0 and source:sub(special_position + 1, special_position + 1) == special then
						search_position = special_position + 2
					else
						brace_depth, search_position = math.max(0, brace_depth + (special == "{" and 1 or -1)), special_position + 1
					end
				elseif brace_depth > 0 then
					search_position = special_position + 1
				elseif source:sub(special_position, special_position + #quotes - 1) == quotes then
					literal_end = special_position + #quotes
				else
					search_position = special_position + 1
				end
			end
			position = literal_end
			literals[#literals + 1] = { literal_start_byte = prefix_start - 1, literal_end_byte = literal_end - 1, literal_prefix = source:sub(prefix_start, found_position - 1):lower(), quote_characters = quotes, containing_line_index = #lines + 1 }
		end
	end
	if depth > 0 then error(("line %d: a bracket isn't closed"):format(line_start_number), 0) end
	finish_line(source_length + 1)
	return lines
end

local function get_literal_content(source, literal)
	--: is(source, String); is(literal, RenpyStringLiteral)
	--: returns(String)
	local quote_length = #literal.quote_characters
	return (source:sub(literal.literal_start_byte + #literal.literal_prefix + quote_length + 1, literal.literal_end_byte - quote_length):gsub("\r\n", "\n"))
end

-- Ren'Py's statements ----------------------------------------------------------------------------

-- Replaces escapes as Lexer.string in renpy/lexer.py does.
local function unescape_dialogue(content)
	--: is(content, String)
	--: returns(String)
	local parts, position = {}, 1 --: is(parts, List(String))
	while true do
		local escape_position = content:find("\\", position, true)
		if not escape_position then break end
		parts[#parts + 1] = content:sub(position, escape_position - 1)
		local escaped, code_point_digits = content:sub(escape_position + 1, escape_position + 1), content:match("^u(%x%x?%x?%x?)", escape_position + 1)
		position = escape_position + 2
		if code_point_digits then
			parts[#parts + 1] = utf8.encode_code_point(tonumber(code_point_digits, 16) or 0)
			position = position + #code_point_digits
		elseif escaped == "n" then parts[#parts + 1] = "\n"
		-- These begin interpolation and text tags unless they are doubled.
		elseif escaped == "{" or escaped == "[" or escaped == "%" then parts[#parts + 1] = escaped .. escaped
		-- A backslash at the end stays. Only the end of a paragraph can have one.
		else parts[#parts + 1] = escaped ~= "" and escaped or "\\" end
	end
	parts[#parts + 1] = content:sub(position)
	return table.concat(parts)
end
-- Returns what the game shows for a string in dialogue, or a choice in a menu.
function M.decode_dialogue_literal(source, literal)
	--: is(source, String); is(literal, RenpyStringLiteral)
	--: returns(String)
	local content = get_literal_content(source, literal)
	if literal.literal_prefix == "r" then return content end
	-- One with three quotes is several paragraphs, each of which is shown by itself.
	if #literal.quote_characters == 3 then
		local content_lines = {} --: is(content_lines, List(String))
		for content_line in (content .. "\n"):gmatch("([^\n]*)\n") do content_lines[#content_lines + 1] = content_line:find("[^ ]") and content_line or "" end
		content = table.concat(content_lines, "\n")
		local paragraphs = {} --: is(paragraphs, List(String))
		for paragraph in (content .. "\n\n"):gmatch("(.-)\n\n+") do
			local trimmed_paragraph = M.trim_whitespace(paragraph)
			if trimmed_paragraph ~= "" then paragraphs[#paragraphs + 1] = unescape_dialogue((trimmed_paragraph:gsub("[ \n]+", " "))) end
		end
		return table.concat(paragraphs, "\n\n")
	end
	return unescape_dialogue((content:gsub("[ \n]+", " ")))
end
-- encode_say_string in renpy/translation/__init__.py. literal: The string that the result replaces.
function M.encode_dialogue_literal(text, literal)
	--: is(text, String); is(literal, RenpyStringLiteral)
	--: returns(String)
	local function escape(part)
		--: is(part, String)
		--: returns(String)
		return (part:gsub('[\\"]', "\\%0"):gsub("\n", "\\n"):gsub(" ( +)", function(further_spaces)
			--: is(further_spaces, String)
			return " " .. ("\\ "):rep(#further_spaces)
		end))
	end
	if #literal.quote_characters == 1 then return '"' .. escape(text) .. '"' end
	local paragraphs = {} --: is(paragraphs, List(String))
	for paragraph in (text .. "\n\n"):gmatch("(.-)\n\n+") do paragraphs[#paragraphs + 1] = escape(paragraph) end
	return '"""' .. table.concat(paragraphs, "\n\n") .. '"""'
end

-- Python -----------------------------------------------------------------------------------------

local PYTHON_ESCAPES = { ["\n"] = "", ["\\"] = "\\", ["'"] = "'", ['"'] = '"', a = "\a", b = "\b", f = "\f", n = "\n", r = "\r", t = "\t", v = "\v" } --: is(PYTHON_ESCAPES, Map(String, String))
local PYTHON_ESCAPE_DIGITS = { x = 2, u = 4, U = 8 } --: is(PYTHON_ESCAPE_DIGITS, Map(String, Number))

-- Returns the text of a literal of Python (its language reference, section 2.4.1), or nil if it isn't a text that is known without running code.
function M.find_python_literal_text(source, literal)
	--: is(source, String); is(literal, RenpyStringLiteral)
	--: returns(Optional(String))
	if literal.literal_prefix:find("[bf]") or literal.quote_characters:sub(1, 1) == "`" then return nil end
	local content = get_literal_content(source, literal)
	if literal.literal_prefix:find("r", 1, true) then return content end
	local parts, position = {}, 1 --: is(parts, List(String))
	while true do
		local escape_position = content:find("\\", position, true)
		if not escape_position then break end
		parts[#parts + 1] = content:sub(position, escape_position - 1)
		local escaped = content:sub(escape_position + 1, escape_position + 1)
		local digit_count, octal_digits = PYTHON_ESCAPE_DIGITS[escaped], content:match("^[0-7][0-7]?[0-7]?", escape_position + 1)
		if digit_count then
			local digits = content:sub(escape_position + 2, escape_position + 1 + digit_count)
			local code_point = #digits == digit_count and not digits:find("%X") and tonumber(digits, 16)
			if not code_point or code_point > 0x10FFFF or code_point >= 0xD800 and code_point < 0xE000 then return nil end
			parts[#parts + 1] = utf8.encode_code_point(code_point)
			position = escape_position + 2 + digit_count
		elseif octal_digits then
			parts[#parts + 1] = utf8.encode_code_point(tonumber(octal_digits, 8) or 0)
			position = escape_position + 1 + #octal_digits
		elseif escaped == "N" then
			return nil
		else
			parts[#parts + 1] = PYTHON_ESCAPES[escaped] or "\\" .. escaped
			position = escape_position + 2
		end
	end
	parts[#parts + 1] = content:sub(position)
	return table.concat(parts)
end
function M.encode_python_literal(text)
	--: is(text, String)
	--: returns(String)
	return '"' .. text:gsub('[\\"]', "\\%0"):gsub("\n", "\\n"):gsub("\r", "\\r"):gsub("\t", "\\t"):gsub("%z", "\\x00") .. '"'
end

-- python_text_role: "marked for translation": The argument of _() or a similar function. "character name": The first argument of Character(). "whole expression": The
-- code is nothing else than this string.
-- text_start_byte, text_end_byte: Of all literals of the text, as several in a row are one string.
--: PythonCodeText = { python_text = String, python_text_role = OneOf("marked for translation", "character name", "whole expression"), text_start_byte = Number, text_end_byte = Number }
-- unmarked_string_count: How many other strings are in the code.
--: PythonCodeTexts = { python_code_texts = List(PythonCodeText), unmarked_string_count = Number }

-- source: What contains the literals, all of the same code from code_start_byte to before code_end_byte.
function M.find_python_code_texts(source, code_start_byte, code_end_byte, literals)
	--: is(source, String); is(code_start_byte, Number); is(code_end_byte, Number); is(literals, List(RenpyStringLiteral))
	--: returns(PythonCodeTexts)
	local texts, other_string_count, index = {}, 0, 1 --: is(texts, List(PythonCodeText))
	while literals[index] do
		local first_literal, last_literal = literals[index], literals[index]
		if not first_literal or not last_literal then break end
		local text, literal_count = M.find_python_literal_text(source, first_literal), 1
		while true do
			local next_literal = literals[index + literal_count]
			if not next_literal or source:sub(last_literal.literal_end_byte + 1, next_literal.literal_start_byte):find("[^%s\\]") then break end
			local next_text = M.find_python_literal_text(source, next_literal)
			text = text and next_text and text .. next_text or nil
			last_literal, literal_count = next_literal, literal_count + 1
		end
		-- More than enough for the names of these functions.
		local code_before = source:sub(math.max(code_start_byte, first_literal.literal_start_byte - 64) + 1, first_literal.literal_start_byte)
		local behind_position = source:find("%S", last_literal.literal_end_byte + 1) or code_end_byte + 1
		local character_behind = behind_position <= code_end_byte and source:sub(behind_position, behind_position) or ""
		local role = nil --: is(role, Optional(OneOf("marked for translation", "character name", "whole expression")))
		local function_name = (" " .. code_before):match("[^%w_.]([%a_][%w_]*)%s*%(%s*$")
		if function_name and (function_name == "_" or function_name == "__" or function_name == "___" or function_name == "_p") and character_behind == ")" then role = "marked for translation"
		elseif function_name == "Character" and (character_behind == ")" or character_behind == ",") then role = "character name"
		elseif index == 1 and character_behind == "" and not source:sub(code_start_byte + 1, first_literal.literal_start_byte):find("%S") then role = "whole expression" end
		if text and role then texts[#texts + 1] = { python_text = text, python_text_role = role, text_start_byte = first_literal.literal_start_byte, text_end_byte = last_literal.literal_end_byte }
		elseif first_literal.literal_prefix ~= "b" then other_string_count = other_string_count + 1 end
		index = index + literal_count
	end
	return { python_code_texts = texts, unmarked_string_count = other_string_count }
end

return M
