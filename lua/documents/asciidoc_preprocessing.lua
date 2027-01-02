-- Applies what AsciiDoc does with whole lines before blocks are read: conditions, definitions of attributes and comments.
-- https://docs.asciidoctor.org/asciidoc/latest/directives/conditionals/ and attributes/attribute-entries/
local inline_markup = require("documents.asciidoc_inline_markup")
local line_based_markup = require("documents.line_based_markup")

local M = {}

-- The attributes that Asciidoctor sets when it creates HTML, as far as documents have conditions on them.
local PREDEFINED_ATTRIBUTES = { asciidoctor = "", ["asciidoctor-version"] = "2.0.23", backend = "html5", ["backend-html5"] = "", basebackend = "html", ["basebackend-html"] = "", doctype = "article", ["doctype-article"] = "", filetype = "html", ["filetype-html"] = "", outfilesuffix = ".html", ["safe-mode-name"] = "secure" } --: is(PREDEFINED_ATTRIBUTES, Map(String, String))
local MAX_ATTRIBUTE_VALUE_BYTES = 2 ^ 16

-- Returns the delimiter that ends the block which begins with this line, or nil if it begins none.
function M.find_closing_delimiter(line_text)
	--: is(line_text, String)
	--: returns(Optional(String))
	if line_text == "--" then return line_text end
	local character = line_text:match("^([%-.=*_+/])%1%1%1") or line_text:match("^[|,:!]===")
	if character and #character == 1 then return line_text == character:rep(#line_text) and line_text or nil end
	if character then return line_text:find("^.=+$") and line_text or nil end
	return line_text:find("^```[^`]*$") and "```" or nil
end

-- Whether the line underlines the one before it, which makes that a heading.
function M.is_heading_underline(line_text, previous_line_text)
	--: is(line_text, String); is(previous_line_text, String)
	--: returns(Boolean)
	local character = line_text:match("^[=%-~^+]")
	if not character or #line_text < 3 or line_text ~= character:rep(#line_text) or not previous_line_text:find("[%w\128-\255]") or previous_line_text:find("^[ .%[]") then return false end
	local _, title_length = previous_line_text:gsub("[^\128-\191]", "")
	return math.abs(title_length - #line_text) <= 1
end

-- Defines or unsets an attribute for everything after this byte of the document.
function M.define_attribute(context, name, value, source_byte)
	--: is(context, inline_markup.AsciidocInlineContext); is(name, String); is(value, Optional(String)); is(source_byte, Number)
	--: returns()
	local lowercase_name = name:lower()
	local definitions = context.attribute_definitions[lowercase_name] or {}
	local definition = { attribute_version = source_byte, document_attribute_value = value } --: is(definition, inline_markup.AsciidocAttributeDefinition)
	definitions[#definitions + 1] = definition
	context.attribute_definitions[lowercase_name] = definitions
end

-- Whether a comparison such as "{backend}" == "html5" is true, or nil if it isn't a valid one.
local function evaluate_comparison(expression)
	--: is(expression, String)
	--: returns(Optional(Boolean))
	local operator_position, operator_end = expression:find("[=!<>]=?")
	if not operator_position or not operator_end then return nil end
	local left_operand, operator, right_operand = line_based_markup.remove_trailing_space(expression:sub(1, operator_position - 1):gsub("^%s+", "")), expression:sub(operator_position, operator_end), line_based_markup.remove_trailing_space(expression:sub(operator_end + 1):gsub("^%s+", ""))
	local left_text, right_text = left_operand:match("^[\"'](.*)[\"']$"), right_operand:match("^[\"'](.*)[\"']$")
	if left_text or right_text then
		local left_value, right_value = left_text or left_operand, right_text or right_operand
		if operator == "==" then return left_value == right_value elseif operator == "!=" then return left_value ~= right_value elseif operator == "<" then return left_value < right_value elseif operator == "<=" then return left_value <= right_value
		elseif operator == ">" then return left_value > right_value elseif operator == ">=" then return left_value >= right_value end
		return nil
	end
	local left_number, right_number = tonumber(left_operand), tonumber(right_operand)
	if operator == "==" then return left_operand == right_operand or left_number ~= nil and left_number == right_number elseif operator == "!=" then return left_operand ~= right_operand and (not left_number or left_number ~= right_number) end
	if not left_number or not right_number then return nil end
	if operator == "<" then return left_number < right_number elseif operator == "<=" then return left_number <= right_number elseif operator == ">" then return left_number > right_number elseif operator == ">=" then return left_number >= right_number end
	return nil
end

-- Returns the lines that remain. The attributes are defined in the context.
function M.preprocess_lines(context, lines)
	--: is(context, inline_markup.AsciidocInlineContext); is(lines, line_based_markup.MarkupLines)
	--: returns(line_based_markup.MarkupLines)
	local session, line_texts, line_source_bytes = context.inline_session, {}, {} --: is(line_texts, List(String)); is(line_source_bytes, List(Number))
	-- are_enclosing_conditions_true: One for each open condition. Lines are kept if all are true.
	local are_enclosing_conditions_true, is_skipping, verbatim_delimiter, is_in_header, has_header, line = {}, false, nil, false, false, 1 --: is(are_enclosing_conditions_true, List(Boolean)); is(is_skipping, Boolean); is(verbatim_delimiter, Optional(String)); is(line, Number)
	for name, value in pairs(PREDEFINED_ATTRIBUTES) do M.define_attribute(context, name, value, -1) end
	local function expand(text, source_byte)
		--: is(text, String); is(source_byte, Number)
		--: returns(String)
		return inline_markup.expand_attribute_references(context, { joined_text = text, joined_line_offsets = { 0 }, joined_line_source_bytes = { source_byte } }, source_byte).joined_text
	end
	-- Returns whether the names, of which all or only one have to be set, are set.
	local function are_attributes_set(names, source_byte)
		--: is(names, String); is(source_byte, Number)
		--: returns(Boolean)
		local requires_all = names:find("+", 1, true) ~= nil
		for name in names:gmatch("[^,+]+") do
			local is_set = inline_markup.find_attribute_value(context, name, source_byte) ~= nil
			if is_set ~= requires_all then return is_set end
		end
		return requires_all
	end
	while line <= #lines.line_texts do
		session.pause_if_slice_is_over()
		local text, source_byte, previous_text = lines.line_texts[line] or "", lines.line_source_bytes[line] or 0, line_texts[#line_texts] or ""
		line = line + 1
		local directive, names, content = nil, "", "" --: is(directive, Optional(String)); is(names, String); is(content, String)
		if text:find("^if") or text:find("^endif::") then
			local found_directive, found_names, found_content = text:match("^(%l+)::([^%s%[]*)%[(.*)%]$")
			if found_directive == "ifdef" or found_directive == "ifndef" or found_directive == "ifeval" or found_directive == "endif" then directive, names, content = found_directive, found_names or "", found_content or "" end
		end
		if directive == "endif" then
			are_enclosing_conditions_true[#are_enclosing_conditions_true] = nil
			is_skipping = false
			if are_enclosing_conditions_true[#are_enclosing_conditions_true] == false then is_skipping = true end
			continue
		elseif directive then
			local is_true = nil --: is(is_true, Optional(Boolean))
			if directive == "ifeval" then is_true = evaluate_comparison(expand(content, source_byte)) else is_true = are_attributes_set(names, source_byte) == (directive == "ifdef") end
			if is_true == nil then
				session.report_unread_content("a condition", "conditions", "they can't be evaluated, so their content is shown")
				is_true = true
			end
			if directive == "ifeval" or content == "" then
				-- Within a part that is left out, all others are as well.
				are_enclosing_conditions_true[#are_enclosing_conditions_true + 1] = is_true and not is_skipping
				is_skipping = is_skipping or not is_true
				continue
			elseif not is_true then continue end
			text, source_byte = content, source_byte + #text - #content - 1
		end
		if is_skipping then continue end
		if text:find("^\\%l+::") and (text:find("^\\include::") or text:find("^\\ifn?def::") or text:find("^\\ifeval::") or text:find("^\\endif::")) then text, source_byte = text:sub(2), source_byte + 1
		elseif verbatim_delimiter then
			local is_end = text == verbatim_delimiter
			if verbatim_delimiter:sub(1, 4) == "////" then
				if is_end then verbatim_delimiter = nil end
				continue
			end
			if is_end then verbatim_delimiter = nil end
		elseif text == "" then is_in_header = false
		elseif text:find("^//[^/]") or text == "//" then
			-- It doesn't end a paragraph. After an empty line, it separates lists.
			if previous_text ~= "" then continue end
			text = "//"
		else
			local name, value = text:match("^:(!?[%w_][%w_%-]*!?):%s*(.*)$")
			local delimiter = M.find_closing_delimiter(text)
			if name and value and (previous_text == "" or previous_text == "//" or is_in_header) and (text:find(":$") or text:find("^:[^:]+: ")) then
				local value_parts, value_part = {}, value --: is(value_parts, List(String)); is(value_part, String)
				while value_part:sub(-2) == " \\" and line <= #lines.line_texts do
					local is_hard_break = value_part:sub(-4) == " + \\"
					value_parts[#value_parts + 1] = value_part:sub(1, is_hard_break and -5 or -3) .. (is_hard_break and "\n" or " ")
					value_part = (lines.line_texts[line] or ""):gsub("^ +", "")
					line = line + 1
					session.pause_if_slice_is_over()
				end
				value = table.concat(value_parts) .. value_part
				local is_unset = name:find("!", 1, true) ~= nil
				local expanded_value = expand(value, source_byte)
				if #expanded_value > MAX_ATTRIBUTE_VALUE_BYTES then session.report_unread_content("the value of an attribute", "values of attributes", "they are too long") expanded_value = "" end
				M.define_attribute(context, name:gsub("!", ""), not is_unset and expanded_value or nil, source_byte)
				continue
			elseif delimiter and not M.is_heading_underline(text, previous_text) then
				if delimiter:find("^%-%-%-") or delimiter:find("^%.") or delimiter == "```" or delimiter:find("^%+") then verbatim_delimiter = delimiter
				elseif delimiter:find("^/") then
					verbatim_delimiter = delimiter
					if previous_text ~= "" then continue end
					text = "//"
				end
			elseif not has_header and text:find("^[=#] +%S") and previous_text:find("^/*$") then is_in_header, has_header = true, true end
		end
		line_texts[#line_texts + 1], line_source_bytes[#line_source_bytes + 1] = text, source_byte
	end
	return { line_texts = line_texts, line_source_bytes = line_source_bytes }
end

return M
