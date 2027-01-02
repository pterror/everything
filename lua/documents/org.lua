-- Reads and writes Org documents (https://orgmode.org/worg/org-syntax.html), which can be changed in place. Uses the parser of
-- documents.markdown with rules for Org.
--
-- These aren't in the Document, but stay in the source: lines with "#+name:", "<<target>>", comments, drawers such as ":PROPERTIES:",
-- planning lines, and the keyword, priority and tags of a heading. Syntax that isn't supported, such as "[fn:1]", is read as text.
-- A zero-width space separates a character from what would make it markup. It isn't in the texts.
-- The destination of a link is as in Org: "file:a.org::*Heading", "id:…", "*Heading", "https://…".
local documents = require("documents.document")
local document_parsing_session = require("documents.document_parsing_session")
local html = require("documents.html")
local markdown = require("documents.markdown")
local nested_markup = require("documents.nested_markup")
local org_interfaces = require("documents.org_interfaces")
local results = require("results")
local source_mapped_document = require("documents.source_mapped_document")

local M = {}

--: local Block = documents.DocumentBlock
--: local TextBlock = documents.TextBlock
--: local SourceLine = markdown.SourceLine
--: local BlockParser = markdown.BlockParser
--: local BlockRule = markdown.BlockRule
--: local InlineRule = markdown.InlineRule
-- What a heading has besides its title.
-- start_byte, end_byte: The title.
-- todo_keyword: Such as "TODO". priority: Such as "A".
--: Headline = { todo_keyword = Optional(String), is_done = Boolean, priority = Optional(String), tag_names = List(String), start_byte = Number, end_byte = Number }

M.FORMAT = { name = "Org", file_extension = "org" } --: is(M.FORMAT, documents.DocumentFormat)

local ZERO_WIDTH_SPACE = "\226\128\139"
-- Org itself only defines TODO and DONE. The others are common additions. "#+TODO:" lines aren't read.
local OPEN_KEYWORDS = { TODO = true, NEXT = true, WAITING = true, WAIT = true, STARTED = true, HOLD = true, DOING = true } --: is(OPEN_KEYWORDS, Set(String))
local DONE_KEYWORDS = { DONE = true, CANCELLED = true, CANCELED = true } --: is(DONE_KEYWORDS, Set(String))
local STYLE_BY_MARKER = { ["*"] = "strong", ["/"] = "emphasized", _ = "underlined", ["+"] = "struck" } --: is(STYLE_BY_MARKER, Map(String, documents.InlineStyle))
local IMAGE_FILE_EXTENSIONS = { png = true, jpg = true, jpeg = true, gif = true, svg = true, webp = true, avif = true, bmp = true } --: is(IMAGE_FILE_EXTENSIONS, Set(String))

local slice_line, trim_line = markdown.slice_source_line_from_position, markdown.trim_source_line
local function never_ends_paragraph()
	--: returns(Boolean)
	return false
end

-- text: A heading without its stars.
function M.parse_headline(text)
	--: is(text, String)
	--: returns(Headline)
	local position, todo_keyword, is_done = 1, nil, false
	--: is(todo_keyword, Optional(String))
	local first_word, next_position = text:match("^(%u+)%f[ \t%z][ \t]*()")
	if first_word and next_position and (OPEN_KEYWORDS[first_word] or DONE_KEYWORDS[first_word]) then todo_keyword, is_done, position = first_word, DONE_KEYWORDS[first_word] == true, next_position end
	local priority, after_priority_position = text:match("^%[#(%w)%][ \t]*()", position)
	if after_priority_position then position = after_priority_position end
	local tags, tag_names, text_end_byte = text:match("[ \t]:([%w_@#%%:\128-\255]+):[ \t]*$", position - 1), {}, #text
	--: is(tag_names, List(String))
	if not tags and position == 1 then tags = text:match("^:([%w_@#%%:\128-\255]+):[ \t]*$") end
	if tags then
		for tag_name in tags:gmatch("[^:]+") do tag_names[#tag_names + 1] = tag_name end
		text_end_byte = (text:find("[ \t]*:[%w_@#%%:\128-\255]+:[ \t]*$") or #text + 1) - 1
	end
	return { todo_keyword = todo_keyword, is_done = is_done, priority = priority, tag_names = tag_names, start_byte = math.min(position - 1, text_end_byte), end_byte = text_end_byte }
end

local parse_headline = M.parse_headline
local heading_rule = { parse = function(lines, line_number, block_parser)
	local line = lines[line_number]
	if not line or block_parser.line_prefix ~= "" then return nil end
	local stars, text_position = line.text:match("^(%*+)[ \t]+()")
	if not stars or not text_position then return nil end
	local headline = trim_line(slice_line(line, text_position))
	local headline_parts = parse_headline(headline.text)
	local title_line = slice_line(headline, headline_parts.start_byte + 1)
	title_line.text = headline.text:sub(headline_parts.start_byte + 1, headline_parts.end_byte)
	local block = { discriminator = "heading", text = "", marks = {}, level = #stars, name = nil } --: is(block, TextBlock)
	block_parser.queue_inline_parsing(block, { title_line }, "heading")
	-- The planning line and the drawers below a heading are part of it.
	local last_line_number = line_number
	while true do
		local next_line = lines[last_line_number + 1]
		if not next_line then break end
		if next_line.text:find("^[ \t]*%u+: *[<%[]") and (next_line.text:find("DEADLINE:", 1, true) or next_line.text:find("SCHEDULED:", 1, true) or next_line.text:find("CLOSED:", 1, true)) then last_line_number = last_line_number + 1
		elseif next_line.text:find("^[ \t]*:[%w_-]+:[ \t]*$") then
			local drawer_end_number = last_line_number + 2
			while lines[drawer_end_number] and not (lines[drawer_end_number] or line).text:lower():find("^[ \t]*:end:[ \t]*$") do drawer_end_number = drawer_end_number + 1 end
			if not lines[drawer_end_number] then break end
			last_line_number = drawer_end_number
		else break end
	end
	block_parser.add_block(block, line_number, last_line_number)
	return last_line_number + 1
end, ends_paragraph = function(line) return line.text:find("^%*+[ \t]") ~= nil end } --: is(heading_rule, BlockRule)

-- Skips keywords such as "#+title: …", comments ("# …") and drawers (":NAME: … :END:").
local hidden_line_rule = { parse = function(lines, line_number)
	local line = lines[line_number]
	if not line then return nil end
	if line.text:find("^[ \t]*#%+[%w_%-]+%[?[^ \t:]*:") or line.text:find("^[ \t]*#[ \t]") or line.text:find("^[ \t]*#$") then return line_number + 1 end
	if not line.text:find("^[ \t]*:[%w_-]+:[ \t]*$") then return nil end
	local drawer_end_number = line_number + 1
	while true do
		local next_line = lines[drawer_end_number]
		if not next_line or next_line.text:find("^%*+[ \t]") then return nil end
		if next_line.text:lower():find("^[ \t]*:end:[ \t]*$") then return drawer_end_number + 1 end
		drawer_end_number = drawer_end_number + 1
	end
end, ends_paragraph = function(line) return line.text:find("^[ \t]*#%+[%w_%-]+") ~= nil or line.text:find("^[ \t]*:[%w_-]+:[ \t]*$") ~= nil end } --: is(hidden_line_rule, BlockRule)

local function create_code_block(lines, first_line_number, last_line_number, remove_indentation, language, block_parser)
	--: is(lines, List(SourceLine)); is(first_line_number, Number); is(last_line_number, Number); is(remove_indentation, Function({ SourceLine }, { SourceLine })); is(language, Optional(String)); is(block_parser, BlockParser)
	--: returns(TextBlock)
	local text_builder, opening_line = source_mapped_document.create_text_builder(1, block_parser.parsed_document.mark_places), lines[first_line_number - 1]
	for line_index = first_line_number, last_line_number do
		local line, next_line = lines[line_index], lines[line_index + 1]
		if line then
			local content_line = remove_indentation(line)
			-- In code, a comma escapes a "*" or "#+" at the beginning of a line.
			local source_start_byte = content_line.source_start_byte
			if content_line.text:find("^[ \t]*,+%*") or content_line.text:find("^[ \t]*,+#%+") then
				local comma_position = content_line.text:find(",", 1, true) or 1
				text_builder.add_text(content_line.text:sub(1, comma_position - 1), source_start_byte, source_start_byte + comma_position - 1, true, "code")
				text_builder.add_text(content_line.text:sub(comma_position + 1), source_start_byte + comma_position, source_start_byte + #content_line.text, true, "code")
			else text_builder.add_text(content_line.text, source_start_byte, source_start_byte + #content_line.text, true, "code") end
			if line_index < last_line_number and next_line then text_builder.add_text("\n", line.source_end_byte, remove_indentation(next_line).source_start_byte, remove_indentation(next_line).source_start_byte == line.source_end_byte + 1, "code") end
		end
	end
	local block = { discriminator = "code", text = text_builder.get_text(), marks = text_builder.marks, language = language } --: is(block, TextBlock)
	block_parser.parsed_document.text_places[block] = text_builder.create_text_place("fenced", first_line_number > last_line_number and opening_line and opening_line.source_end_byte or nil, block_parser.line_prefix)
	return block
end

local block_rule = { parse = function(lines, line_number, block_parser)
	local line = lines[line_number]
	if not line then return nil end
	local name, parameters = line.text:match("^[ \t]*#%+[bB][eE][gG][iI][nN]_(%S+)[ \t]*(.-)[ \t]*$")
	if not name or not parameters then return nil end
	name = name:lower()
	local last_line_number = line_number + 1
	while true do
		local next_line = lines[last_line_number]
		if not next_line then return nil end
		if next_line.text:lower():match("^[ \t]*#%+end_(%S+)[ \t]*$") == name then break end
		last_line_number = last_line_number + 1
	end
	if name == "src" or name == "example" or name == "export" then
		-- The indentation of the first line isn't part of the code if all other lines have it, too.
		local first_line = lines[line_number + 1]
		local indentation = first_line and last_line_number > line_number + 1 and first_line.text:match("^[ ]*") or ""
		for i = line_number + 1, last_line_number - 1 do
			local content_line = lines[i]
			if content_line and content_line.text:find("%S") and content_line.text:sub(1, #indentation) ~= indentation then indentation = "" end
		end
		block_parser.add_block(create_code_block(lines, line_number + 1, last_line_number - 1, function(content_line) return slice_line(content_line, math.min(#indentation, #content_line.text) + 1) end, name ~= "example" and parameters:match("^[%w_+#%-]+") or nil, block_parser), line_number, last_line_number)
	else
		local content_lines = {}
		--: is(content_lines, List(SourceLine))
		for i = line_number + 1, last_line_number - 1 do content_lines[#content_lines + 1] = lines[i] end
		local blocks = block_parser.parse_blocks(content_lines, block_parser.line_prefix)
		if name == "quote" then block_parser.add_block({ discriminator = "quote", blocks = blocks }, line_number, last_line_number) elseif name == "comment" then return last_line_number + 1 else block_parser.add_block({ discriminator = "group", group_role = name, blocks = blocks }, line_number, last_line_number) end
	end
	return last_line_number + 1
end, ends_paragraph = never_ends_paragraph } --: is(block_rule, BlockRule)

local fixed_width_rule = { parse = function(lines, line_number, block_parser)
	local next_line_number = line_number
	while lines[next_line_number] and (lines[next_line_number] or { text = "" }).text:find("^[ \t]*:%f[ \t%z]") do next_line_number = next_line_number + 1 end
	if next_line_number == line_number then return nil end
	block_parser.add_block(create_code_block(lines, line_number, next_line_number - 1, function(content_line) return slice_line(content_line, content_line.text:match("^[ \t]*: ?()") or 1) end, nil, block_parser), line_number, next_line_number - 1)
	return next_line_number
end, ends_paragraph = function(line) return line.text:find("^[ \t]*:%f[ \t%z]") ~= nil end } --: is(fixed_width_rule, BlockRule)

local horizontal_rule = { parse = function(lines, line_number, block_parser)
	local line = lines[line_number]
	if not line or not line.text:find("^[ \t]*%-%-%-%-%-+[ \t]*$") then return nil end
	block_parser.add_block({ discriminator = "thematic break" }, line_number, line_number)
	return line_number + 1
end, ends_paragraph = function(line) return line.text:find("^[ \t]*%-%-%-%-%-+[ \t]*$") ~= nil end } --: is(horizontal_rule, BlockRule)

local table_rule = { parse = function(lines, line_number, block_parser)
	local table_rows, next_line_number, is_before_first_rule = {}, line_number, true
	--: is(table_rows, List(List(documents.DocumentTableCell)))
	while true do
		local line = lines[next_line_number]
		if not line or not line.text:find("^[ \t]*|") then break end
		if line.text:find("^[ \t]*|%-") then
			-- The rows above the first rule are the header.
			if is_before_first_rule and #table_rows > 0 then for _, row in ipairs(table_rows) do for _, cell in ipairs(row) do cell.is_header = true end end end
			is_before_first_rule = false
		else
			local row, row_line = {}, trim_line(line)
			--: is(row, List(documents.DocumentTableCell))
			row_line = slice_line(row_line, 2)
			local cell_position = 1
			while cell_position <= #row_line.text do
				local cell_end_position = row_line.text:find("|", cell_position, true) or #row_line.text + 1
				local cell_line = slice_line(row_line, cell_position)
				cell_line.text = cell_line.text:sub(1, cell_end_position - cell_position)
				cell_line = trim_line(cell_line)
				local block = { discriminator = "paragraph", text = "", marks = {} } --: is(block, TextBlock)
				block_parser.queue_inline_parsing(block, { cell_line }, "cell")
				row[#row + 1] = { blocks = cell_line.text ~= "" and { block } or {}, is_header = false, column_span = 1, row_span = 1 }
				cell_position = cell_end_position + 1
			end
			table_rows[#table_rows + 1] = row
		end
		next_line_number = next_line_number + 1
	end
	if next_line_number == line_number then return nil end
	block_parser.add_block({ discriminator = "table", rows = table_rows }, line_number, next_line_number - 1)
	return next_line_number
end, ends_paragraph = function(line) return line.text:find("^[ \t]*|") ~= nil end } --: is(table_rule, BlockRule)

-- Lists are as in Markdown, but "*" doesn't begin an item.
local markdown_list_rule = markdown.block_rules.list
local list_rule = { parse = function(lines, line_number, block_parser)
	local line = lines[line_number]
	if not markdown_list_rule or not line or line.text:find("^[ \t]*%*") then return nil end
	local indentation = line.text:match("^[ ]*") or ""
	if #indentation > 3 then
		-- In Markdown, the first item can be indented by at most three spaces.
		local adjusted_lines = {}
		--: is(adjusted_lines, List(SourceLine))
		for i, original_line in ipairs(lines) do adjusted_lines[i] = i >= line_number and original_line.text:sub(1, #indentation) == indentation and slice_line(original_line, #indentation + 1) or original_line end
		return markdown_list_rule.parse(adjusted_lines, line_number, block_parser)
	end
	return markdown_list_rule.parse(lines, line_number, block_parser)
end, ends_paragraph = function(line) return line.text:find("^[ \t]*[-+][ \t]") ~= nil or line.text:find("^[ \t]*%d+[.)][ \t]") ~= nil end } --: is(list_rule, BlockRule)

local paragraph_rule = { parse = function(lines, line_number, block_parser)
	local content_lines, next_line_number = {}, line_number
	--: is(content_lines, List(SourceLine))
	while true do
		local line = lines[next_line_number]
		if not line or not line.text:find("[^ \t]") then break end
		if next_line_number > line_number and block_parser.ends_paragraph(line) then break end
		content_lines[#content_lines + 1] = slice_line(line, line.text:find("[^ \t]") or 1)
		next_line_number = next_line_number + 1
	end
	local last_content_line = content_lines[#content_lines]
	if last_content_line then last_content_line.text = last_content_line.text:match("^(.-)[ \t]*$") or "" end
	local block = { discriminator = "paragraph", text = "", marks = {} } --: is(block, TextBlock)
	block_parser.queue_inline_parsing(block, content_lines, "paragraph")
	block_parser.add_block(block, line_number, next_line_number - 1)
	return next_line_number
end, ends_paragraph = never_ends_paragraph } --: is(paragraph_rule, BlockRule)

local zero_width_space_rule = { trigger_characters = "\226", parse = function(text, position, inline_parser)
	if text:sub(position, position + 2) ~= ZERO_WIDTH_SPACE then return nil end
	inline_parser.add_inline_mark(function() return nil end, position, position + 3, position + 3, position + 3)
	return position + 3
end } --: is(zero_width_space_rule, InlineRule)

-- At the beginning of another mark's content, markup can begin whatever is before it.
local function can_begin_markup(text, position, inline_parser)
	--: is(text, String); is(position, Number); is(inline_parser, markdown.InlineParser)
	--: returns(Boolean)
	return position == inline_parser.first_parsed_position or text:find("^[%s%-({'\"\139]", position - 1) ~= nil
end
local function find_closing_marker(text, position, marker, inline_parser)
	--: is(text, String); is(position, Number); is(marker, String); is(inline_parser, markdown.InlineParser)
	--: returns(Optional(Number))
	local search_position = position + 1
	if not text:find("^%S", search_position) or text:sub(search_position, search_position + 2) == ZERO_WIDTH_SPACE then return nil end
	while true do
		local marker_position = text:find(marker, search_position + 1, true)
		if not marker_position or marker_position > inline_parser.last_parsed_position then return nil end
		-- Emphasis can contain at most one line break.
		if text:sub(position, marker_position):find("\n[^\n]*\n") then return nil end
		if not text:find("^%s", marker_position - 1) and (marker_position == inline_parser.last_parsed_position or text:find("^[%s%-.,;:!?'\")}%[\\\226|]", marker_position + 1)) then return marker_position end
		search_position = marker_position
	end
end
local emphasis_rule = { trigger_characters = "*/_+", parse = function(text, position, inline_parser)
	local marker = text:sub(position, position)
	local style, closing_position = STYLE_BY_MARKER[marker], can_begin_markup(text, position, inline_parser) and find_closing_marker(text, position, marker, inline_parser) or nil
	if not style or not closing_position then return nil end
	inline_parser.add_inline_mark(function(start_byte, end_byte) return { discriminator = "style", start_byte = start_byte, end_byte = end_byte, text_style = style } end, position, position + 1, closing_position, closing_position + 1)
	return closing_position + 1
end } --: is(emphasis_rule, InlineRule)
local verbatim_rule = { trigger_characters = "=~", parse = function(text, position, inline_parser)
	local closing_position = can_begin_markup(text, position, inline_parser) and find_closing_marker(text, position, text:sub(position, position), inline_parser) or nil
	if not closing_position then return nil end
	inline_parser.add_inline_mark(function(start_byte, end_byte) return { discriminator = "code", start_byte = start_byte, end_byte = end_byte } end, position, position + 1, closing_position, closing_position + 1)
	inline_parser.add_inline_text(text:sub(position + 1, closing_position - 1), position + 1, closing_position, true, "code")
	return closing_position + 1
end } --: is(verbatim_rule, InlineRule)

local link_rule = { trigger_characters = "[", parse = function(text, position, inline_parser)
	local raw_destination, destination_end_position = text:match("^%[%[([^%[%]]+)()%]", position)
	if not raw_destination or not destination_end_position or not inline_parser.can_link then return nil end
	local destination = raw_destination:gsub("%s*\n%s*", " ")
	if text:sub(destination_end_position, destination_end_position + 1) == "]]" then
		-- Only these are links to files. Without a prefix, a link searches for a heading or target in the document.
		local file_extension = (raw_destination:find("^file:") or raw_destination:find("^https?:") or raw_destination:find("^%.*/") or raw_destination:find("^~/")) and raw_destination:match("%.(%w+)$")
		local is_image = file_extension ~= nil and IMAGE_FILE_EXTENSIONS[file_extension:lower()] == true
		inline_parser.add_inline_mark(function(start_byte, end_byte)
			if is_image then return { discriminator = "image", start_byte = start_byte, end_byte = end_byte, destination = destination, title = nil } end
			return { discriminator = "link", start_byte = start_byte, end_byte = end_byte, destination = destination, title = nil }
		end, position, position + 2, destination_end_position, destination_end_position + 2)
		inline_parser.add_inline_text(raw_destination, position + 2, destination_end_position, true, "address")
		return destination_end_position + 2
	end
	if text:sub(destination_end_position, destination_end_position + 1) ~= "][" then return nil end
	local closing_position = text:find("]]", destination_end_position + 2, true)
	if not closing_position or closing_position == destination_end_position + 2 then return nil end
	inline_parser.add_inline_mark(function(start_byte, end_byte) return { discriminator = "link", start_byte = start_byte, end_byte = end_byte, destination = destination, title = nil } end, position, destination_end_position + 2, closing_position, closing_position + 2)
	return closing_position + 2
end } --: is(link_rule, InlineRule)

-- Skips targets for links, such as "<<name>>".
local target_rule = { trigger_characters = "<", parse = function(text, position, inline_parser)
	local end_position = text:match("^<<[^<>\n]+>>[ \t]?()", position)
	if not end_position then return nil end
	inline_parser.add_inline_mark(function() return nil end, position, end_position, end_position, end_position)
	return end_position
end } --: is(target_rule, InlineRule)

-- A URL in the text, with or without "<" and ">".
local plain_link_rule = { trigger_characters = "<hm", parse = function(text, position, inline_parser)
	if not inline_parser.can_link then return nil end
	local is_in_angle_brackets = text:sub(position, position) == "<"
	if not is_in_angle_brackets and position > 1 and text:find("^[%w]", position - 1) then return nil end
	local url_position = is_in_angle_brackets and position + 1 or position
	local matched_url = text:match("^https?://[^%s<>%[%]]+", url_position) or text:match("^mailto:[^%s<>%[%]]+", url_position)
	if not matched_url then return nil end
	if not is_in_angle_brackets then matched_url = matched_url:gsub("[.,;:!?'\")]+$", "") elseif text:sub(url_position + #matched_url, url_position + #matched_url) ~= ">" then return nil end
	local url, url_end_position = matched_url, url_position + #matched_url
	inline_parser.add_inline_mark(function(start_byte, end_byte) return { discriminator = "link", start_byte = start_byte, end_byte = end_byte, destination = url, title = nil } end, position, url_position, url_end_position, is_in_angle_brackets and url_end_position + 1 or url_end_position)
	inline_parser.add_inline_text(url, url_position, url_end_position, true, "address")
	return is_in_angle_brackets and url_end_position + 1 or url_end_position
end } --: is(plain_link_rule, InlineRule)

local formula_rule = { trigger_characters = "\\$", parse = function(text, position, inline_parser)
	local matched_source, end_position, is_display = nil, nil, false
	--: is(matched_source, Optional(String)); is(end_position, Optional(Number))
	if text:sub(position, position + 1) == "\\(" then matched_source, end_position = text:match("^(.-)\\%)()", position + 2)
	elseif text:sub(position, position + 1) == "\\[" then
		matched_source, end_position = text:match("^(.-)\\%]()", position + 2)
		is_display = true
	elseif text:sub(position, position + 1) == "$$" then
		matched_source, end_position = text:match("^([^$]+)%$%$()", position + 2)
		is_display = true
	elseif text:sub(position, position) == "$" and not text:find("^[%s$]", position + 1) and (position == 1 or not text:find("^[%w$]", position - 1)) then
		matched_source, end_position = text:match("^([^$\n]+)%$()", position + 1)
		if matched_source and end_position and (matched_source:find("%s$") or text:find("^%w", end_position)) then matched_source = nil end
	end
	if not matched_source or not end_position then return nil end
	local formula_source = matched_source
	markdown.add_tex_formula_to_inline_parser(inline_parser, formula_source, is_display, position, end_position)
	return end_position
end } --: is(formula_rule, InlineRule)

local CHARACTER_BY_ENTITY = { ["\\dollar{}"] = "$", ["\\vert{}"] = "|" } --: is(CHARACTER_BY_ENTITY, Map(String, String))
local line_break_rule = { trigger_characters = "\\\n", parse = function(text, position, inline_parser)
	local entity = text:match("^\\%a+{}", position)
	local character = entity and CHARACTER_BY_ENTITY[entity]
	if entity and character then
		inline_parser.add_inline_text(character, position, position + #entity, false)
		return position + #entity
	end
	local end_position = text:match("^\\\\[ \t]*\n[ \t]*()", position)
	if end_position then
		inline_parser.add_inline_text("\n", position, end_position, false)
		return end_position
	end
	if text:sub(position, position) ~= "\n" then return nil end
	inline_parser.add_inline_text(" ", position, position + 1, false)
	return position + 1
end } --: is(line_break_rule, InlineRule)

local ORG_SYNTAX = { block_rules = { heading_rule, block_rule, hidden_line_rule, fixed_width_rule, horizontal_rule, table_rule, list_rule, paragraph_rule }, inline_rules = { zero_width_space_rule, line_break_rule, formula_rule, link_rule, target_rule, plain_link_rule, verbatim_rule, emphasis_rule }, serializer_extension = nil, is_front_matter_certain = false } --: is(ORG_SYNTAX, markdown.MarkdownSyntax)

local function escape_inline_syntax(text)
	--: is(text, String)
	--: returns(String)
	local escaped_text = (" " .. text):gsub("([%s%-({'\"])([*/_+=~])(%S)", "%1%2" .. ZERO_WIDTH_SPACE .. "%3"):gsub("%[%[", "[" .. ZERO_WIDTH_SPACE .. "["):gsub("\\([(%[])", "\\" .. ZERO_WIDTH_SPACE .. "%1"):gsub("\\\\", "\\" .. ZERO_WIDTH_SPACE .. "\\")
	escaped_text = escaped_text:sub(2)
	-- A single "$" isn't markup.
	if escaped_text:find("%$.*%$") then escaped_text = escaped_text:gsub("%$", "\\dollar{}") end
	escaped_text = escaped_text:gsub("<<", "<" .. ZERO_WIDTH_SPACE .. "<"):gsub("%f[%w](https?)(://)", "%1" .. ZERO_WIDTH_SPACE .. "%2"):gsub("%f[%w]mailto:", "mailto" .. ZERO_WIDTH_SPACE .. ":")
	return escaped_text
end
-- Escapes what would begin another kind of block.
local function escape_line_start(line)
	--: is(line, String)
	--: returns(String)
	if line:find("^%*+%s") or line:find("^[-+]%s") or line:find("^[-+]$") or line:find("^%d+[.)]%s") or line:find("^#") or line:find("^:") or line:find("^|") or line:find("^%-%-%-%-%-") then return ZERO_WIDTH_SPACE .. line end
	return line
end
-- Escapes a text for a paragraph, so that nothing in it is markup.
function M.escape_text(text)
	--: is(text, String)
	--: returns(String)
	return (("\n" .. escape_inline_syntax(text)):gsub("\n([^\n]*)", function(line)
		--: is(line, String)
		return "\\\\\n" .. escape_line_start(line)
	end):sub(4))
end

local MARKER_BY_STYLE = { strong = "*", emphasized = "/", underlined = "_", struck = "+" } --: is(MARKER_BY_STYLE, Map(String, String))
local function serialize_mark(mark, marked_text, preceding_character, following_character, report_data_loss)
	--: is(mark, documents.InlineMark); is(marked_text, String); is(preceding_character, String); is(following_character, String); is(report_data_loss, nested_markup.DataLossCallback)
	--: returns(Optional(nested_markup.MarkMarkup))
	-- Markers only count next to whitespace or punctuation.
	local opening_separator = (preceding_character == "" or preceding_character:find("^[%s%-({'\"]")) and "" or ZERO_WIDTH_SPACE
	local closing_separator = (following_character == "" or following_character:find("^[%s%-.,;:!?'\")}%[]")) and "" or ZERO_WIDTH_SPACE
	if mark.discriminator == "style" then
		local marker = MARKER_BY_STYLE[mark.text_style]
		if not marker then
			report_data_loss("that a text is " .. mark.text_style, "Org has nothing for that", marked_text)
			return nil
		end
		if marked_text == "" or marked_text:find("^%s") or marked_text:find("%s$") then
			report_data_loss("that a text is " .. mark.text_style, "in Org a mark can't begin or end with a space", marked_text)
			return nil
		end
		return { opening = opening_separator .. marker, closing = marker .. closing_separator, replacement = nil }
	elseif mark.discriminator == "code" then
		if marked_text == "" or marked_text:find("^%s") or marked_text:find("%s$") or marked_text:find("\n", 1, true) then
			report_data_loss("that a text is code", "in Org it can't begin or end with a space", marked_text)
			return nil
		end
		local marker = not marked_text:find("=", 1, true) and "=" or not marked_text:find("~", 1, true) and "~" or nil
		if not marker then
			report_data_loss("that a text is code", "it has both signs that Org has for that", marked_text)
			return nil
		end
		return { opening = opening_separator .. marker, closing = marker .. closing_separator, replacement = marked_text }
	elseif mark.discriminator == "link" then
		local destination = mark.destination:gsub("[%[%]]", function(bracket) return ("%%%02X"):format(bracket:byte() or 0) end)
		if marked_text == destination then return { opening = "[[" .. destination .. "]]", closing = "", replacement = "" } end
		if marked_text == "" or marked_text:find("%]%]") then
			report_data_loss("where a text leads", "it can't be a link in Org", mark.destination)
			return nil
		end
		return { opening = "[[" .. destination .. "][", closing = "]]", replacement = nil }
	elseif mark.discriminator == "image" then
		if marked_text ~= "" and marked_text ~= mark.destination then report_data_loss("what a picture is called", "Org has nothing for that", marked_text) end
		if mark.html_width or mark.html_height then report_data_loss("the size of a picture", "it isn't written here in Org yet", mark.destination) end
		return { opening = "[[" .. ((mark.destination:find("^[%w+]+:") or mark.destination:find("^%.*/")) and "" or "file:") .. mark.destination .. "]]", closing = "", replacement = "" }
	elseif mark.discriminator == "formula" then
		if mark.notation ~= "TeX" then report_data_loss("a formula", "Org has only those of TeX", mark.source) end
		return { opening = mark.is_display and "\\[" or "\\(", closing = mark.is_display and "\\]" or "\\)", replacement = mark.source }
	elseif mark.discriminator == "tag" then return { opening = "", closing = "", replacement = nil }
	elseif mark.discriminator == "footnote" then report_data_loss("a note", "it isn't written here in Org yet", documents.plain_text_from_blocks(mark.blocks))
	elseif mark.discriminator == "citation" then report_data_loss("that something is cited", "it isn't written here in Org yet", marked_text)
	elseif mark.discriminator == "insertion" then report_data_loss("that something is only suggested", "Org has nothing for that", marked_text)
	elseif mark.discriminator == "deletion" then report_data_loss("that something is suggested to go", "Org has nothing for that", marked_text)
	elseif mark.discriminator == "comment" then report_data_loss("a comment", "Org has none in a text", mark.text)
	elseif mark.discriminator == "embed" then report_data_loss("embedded content", "Org shows nothing from elsewhere", mark.destination)
	elseif mark.discriminator == "placeholder" then report_data_loss("that a placeholder was written", "Org has nothing for that", mark.placeholder)
	else report_data_loss("something", "it wasn't understood when it was read", mark.description) end
	return nil
end

local function serialize_inline_content(serialize_text_with_marks, text_block, report_data_loss)
	--: is(serialize_text_with_marks, nested_markup.TextWithMarksSerializer(documents.InlineMark))
	--: is(text_block, TextBlock); is(report_data_loss, nested_markup.DataLossCallback)
	--: returns(String)
	return serialize_text_with_marks(text_block.text, text_block.marks, function(text) return (escape_inline_syntax(text):gsub("\n", "\\\\\n")) end, function(mark, marked_text)
		return serialize_mark(mark, marked_text, text_block.text:sub(mark.start_byte, mark.start_byte), text_block.text:sub(mark.end_byte + 1, mark.end_byte + 1), report_data_loss)
	end)
end
local function indent_text(text, first_prefix, other_prefix)
	--: is(text, String); is(first_prefix, String); is(other_prefix, String)
	--: returns(String)
	return first_prefix .. text:gsub("\n([^\n])", "\n" .. other_prefix .. "%1")
end

local function serialize_blocks(serialize_text_with_marks, blocks, report_data_loss)
	--: is(serialize_text_with_marks, nested_markup.TextWithMarksSerializer(documents.InlineMark))
	--: is(blocks, List(Block)); is(report_data_loss, nested_markup.DataLossCallback)
	--: returns(String)
	local serialized_blocks = {}
	--: is(serialized_blocks, List(String))
	for _, block in ipairs(blocks) do
		local text_block, text = documents.text_block_from_block(block), nil
		--: is(text, Optional(String))
		if text_block and text_block.discriminator == "code" then
			local escaped_code = text_block.text:gsub("^([ \t]*)(,*%*)", "%1,%2"):gsub("(\n[ \t]*)(,*%*)", "%1,%2"):gsub("^([ \t]*)(,*#%+)", "%1,%2"):gsub("(\n[ \t]*)(,*#%+)", "%1,%2")
			local name = text_block.language and "src" or "example"
			text = "#+begin_" .. name .. (text_block.language and " " .. text_block.language or "") .. "\n" .. escaped_code .. (escaped_code ~= "" and "\n" or "") .. "#+end_" .. name
		elseif text_block and text_block.discriminator == "heading" then
			local headline = serialize_inline_content(serialize_text_with_marks, text_block, report_data_loss):gsub("\\\\\n", " ")
			local headline_parts = M.parse_headline(headline)
			if headline_parts.todo_keyword or headline_parts.priority then headline = ZERO_WIDTH_SPACE .. headline end
			if #headline_parts.tag_names > 0 then headline = headline .. ZERO_WIDTH_SPACE end
			text = ("*"):rep(text_block.level) .. " " .. headline
		elseif text_block then
			if text_block.text ~= "" or #text_block.marks > 0 then text = (("\n" .. serialize_inline_content(serialize_text_with_marks, text_block, report_data_loss)):gsub("\n([^\n]*)", function(line)
				--: is(line, String)
				return "\n" .. (escape_line_start(line))
			end):sub(2)) end
		elseif block.discriminator == "list" then
			local items = {}
			--: is(items, List(String))
			for i, item in ipairs(block.items) do
				local list_marker = block.is_ordered and block.first_item_number + i - 1 .. ". " or "- "
				local checkbox = item.is_checked == true and "[X] " or item.is_checked == false and "[ ] " or ""
				local item_text, is_tight = "", true
				for block_index, child_block in ipairs(item.blocks) do if child_block.discriminator == "list" then continue else is_tight = is_tight and block_index == 1 end end
				if is_tight then
					local serialized_children = {}
					--: is(serialized_children, List(String))
					for block_index, child_block in ipairs(item.blocks) do serialized_children[block_index] = serialize_blocks(serialize_text_with_marks, { child_block }, report_data_loss) end
					item_text = table.concat(serialized_children, "\n")
				else item_text = serialize_blocks(serialize_text_with_marks, item.blocks, report_data_loss) end
				items[i] = indent_text(checkbox .. item_text, list_marker, (" "):rep(#list_marker))
			end
			text = table.concat(items, "\n")
		elseif block.discriminator == "quote" then text = "#+begin_quote\n" .. serialize_blocks(serialize_text_with_marks, block.blocks, report_data_loss) .. "\n#+end_quote"
		elseif block.discriminator == "group" then text = serialize_blocks(serialize_text_with_marks, block.blocks, report_data_loss)
		elseif block.discriminator == "thematic break" then text = "-----"
		elseif block.discriminator == "table" then
			local lines = {}
			--: is(lines, List(String))
			for i, row in ipairs(block.rows) do
				local cells, is_header_row = {}, #row > 0
				--: is(cells, List(String))
				for column_index, cell in ipairs(row) do
					local first_block = cell.blocks[1]
					local cell_text_block = first_block and documents.text_block_from_block(first_block)
					if #cell.blocks > 1 or first_block and not cell_text_block or cell.column_span > 1 or cell.row_span > 1 then report_data_loss("how a table is divided", "in Org each cell is a text of its own") end
					cells[column_index] = cell_text_block and serialize_inline_content(serialize_text_with_marks, cell_text_block, report_data_loss):gsub("\\\\\n", " "):gsub("|", "\\vert{}") or ""
					is_header_row = is_header_row and cell.is_header
				end
				lines[#lines + 1] = "| " .. table.concat(cells, " | ") .. " |"
				if i == 1 and is_header_row then lines[#lines + 1] = "|" .. ("---+"):rep(#row):sub(1, -2) .. "|" end
			end
			text = table.concat(lines, "\n")
		elseif block.discriminator == "unknown" then report_data_loss("something", "it wasn't understood when it was read", block.description)
		else text = nil end
		if text then serialized_blocks[#serialized_blocks + 1] = text end
	end
	return table.concat(serialized_blocks, "\n\n")
end

function M.create_org_serializer(serialize_text_with_marks)
	--: is(serialize_text_with_marks, nested_markup.TextWithMarksSerializer(documents.InlineMark))
	--: returns(org_interfaces.OrgSerializer)
	return { serialize_blocks_as_org = function(blocks, report_data_loss) return serialize_blocks(serialize_text_with_marks, blocks, report_data_loss) end }
end

local function create_org_document_syntax(org_serializer)
	--: is(org_serializer, org_interfaces.OrgSerializer)
	--: returns(source_mapped_document.DocumentSyntax)
	local parse_with_org_rules = markdown.create_markdown_parse_function(ORG_SYNTAX)
	local function serialize_new_text(text, place, segment_context)
		--: is(text, String); is(place, source_mapped_document.TextPlace); is(segment_context, String)
		--: returns(Optional(String), Optional(String))
		if place.syntax_context == "fenced" then
			if ("\n" .. text):find("\n[ \t]*,*%*") or ("\n" .. text):find("\n[ \t]*,*#%+") then return nil, "a line of code that begins like that can't be written here" end
			return text, nil
		end
		if segment_context == "code" then
			if text:find("[=~\n]") then return nil, "this can't be in code in a line of text" end
			return text, nil
		end
		if segment_context ~= "text" then return nil, "this can only be changed as a whole: take the " .. segment_context .. " away and add another" end
		if text:find("\n", 1, true) and place.syntax_context ~= "paragraph" then return nil, "this is only one line in Org" end
		if place.syntax_context == "cell" and text:find("|", 1, true) then return nil, "\"|\" can't be in a table in Org" end
		local escaped_text = escape_inline_syntax(text):gsub("\n", "\\\\\n")
		if place.syntax_context == "heading" then
			local headline_parts = M.parse_headline(escaped_text)
			if headline_parts.todo_keyword or headline_parts.priority then escaped_text = ZERO_WIDTH_SPACE .. escaped_text end
			if #headline_parts.tag_names > 0 then escaped_text = escaped_text .. ZERO_WIDTH_SPACE end
		end
		return escaped_text, nil
	end
	local function serialize_without_losses(blocks)
		--: is(blocks, List(Block))
		--: returns(Optional(String), Optional(String))
		local text, data_loss_message = nested_markup.serialize_and_return_first_data_loss(function(report_data_loss) return org_serializer.serialize_blocks_as_org(blocks, report_data_loss) end)
		if data_loss_message then return nil, data_loss_message end
		return text, nil
	end
	return { parse = function(texts, pause_if_slice_is_over)
		local parsed_document, error_message = parse_with_org_rules(texts, pause_if_slice_is_over)
		if parsed_document then
			for name, value in ("\n" .. (texts[1] or "")):gmatch("\n#%+(%a+):[ \t]*([^\r\n]*)") do
				if name:lower() == "title" and not parsed_document.title then parsed_document.title = value elseif name:lower() == "author" and value ~= "" then parsed_document.author_names[#parsed_document.author_names + 1] = value end
			end
		end
		return parsed_document, error_message
	end, escape_text = function(text, place, source_segment) return serialize_new_text(text, place, source_segment.segment_context) end, escape_first_text = function(text, place) return serialize_new_text(text, place, "text") end, create_mark_edits = function(texts, block, place, mark, parsed_document)
		if place.syntax_context == "fenced" then return nil, "a block of code has no marks in Org" end
		return source_mapped_document.create_edits_for_serialized_mark(texts, block, place, mark, parsed_document, "Org", function(report_data_loss)
			return serialize_mark(mark, block.text:sub(mark.start_byte + 1, mark.end_byte), block.text:sub(mark.start_byte, mark.start_byte), block.text:sub(mark.end_byte + 1, mark.end_byte + 1), report_data_loss)
		end)
	end, create_unmark_edits = function(texts, block, place, mark, parsed_document, keeps_text) return html.create_unmark_edits(texts, block, place, mark, parsed_document, keeps_text) end, serialize_blocks = function(_, blocks, previous_block_place)
		local text, error_message = serialize_without_losses(blocks)
		if not text then return nil, error_message end
		if not previous_block_place then return text .. "\n\n", nil end
		return "\n\n" .. previous_block_place.line_prefix .. text:gsub("\n([^\n])", "\n" .. previous_block_place.line_prefix .. "%1"), nil
	end, create_suggestion_edits = nil, complete_edits = function(texts, edits)
		local text = texts[1] or ""
		for _, edit in ipairs(edits) do
			local edit_byte = edit.source_start_byte
			local line_start_byte = edit_byte
			while line_start_byte > 0 and text:sub(line_start_byte, line_start_byte) ~= "\n" do line_start_byte = line_start_byte - 1 end
			-- The marker and checkbox of a list item don't count as text.
			local text_before = text:sub(line_start_byte + 1, edit_byte):gsub("^[ \t]*[-+*][ \t]+", ""):gsub("^[ \t]*%d+[.)][ \t]+", ""):gsub("^%[[ X-]%][ \t]+", "")
			if edit.syntax_context == "paragraph" and not text_before:find("[^ \t]") then
				local text_after = text:match("^[^\n]*", edit.source_end_byte + 1) or ""
				if escape_line_start(edit.text .. text_after) ~= edit.text .. text_after then edit.text = ZERO_WIDTH_SPACE .. edit.text end
			end
		end
		return edits
	end }
end

-- Returns the document with its ParsedDocument, or nil, nil and why the content can't be read.
-- org_serializer: Writes what is added to a document.
function M.create_org_parser(org_serializer, event_loop)
	--: is(org_serializer, org_interfaces.OrgSerializer); is(event_loop, results.EventLoop)
	--: returns(org_interfaces.OrgParser)
	local document_syntax = create_org_document_syntax(org_serializer)
	return { parse_org_text = source_mapped_document.create_parse_function_for_single_text_file(event_loop, M.FORMAT, document_syntax) }
end

function M.create_reader(org_parser, run_in_slices)
	--: is(org_parser, org_interfaces.OrgParser); is(run_in_slices, results.RunInSlices)
	--: returns(documents.DocumentReader)
	return { supported_formats = { M.FORMAT }, read_document = function(serialized_document, callback)
		--: is(serialized_document, documents.SerializedDocument); is(callback, results.ResultCallback(results.WithDataLosses(documents.Document)))
		return document_parsing_session.read_document_in_slices(run_in_slices, serialized_document.content, false, function(session, content)
			local document, _, error_message = org_parser.parse_org_text(content, session.pause_if_slice_is_over)
			if not document then return nil, error_message or "" end
			return document, nil
		end, callback)
	end }
end

function M.create_writer(org_serializer, event_loop)
	--: is(org_serializer, org_interfaces.OrgSerializer); is(event_loop, results.EventLoop)
	--: returns(documents.DocumentWriter)
	return { supported_formats = { M.FORMAT }, write_document = function(new_document, callback)
		--: is(new_document, documents.NewDocument); is(callback, results.ResultCallback(results.WithDataLosses(String)))
		local data_losses, title = {}, new_document.title
		--: is(data_losses, List(results.DataLoss))
		local text = org_serializer.serialize_blocks_as_org(new_document.blocks, nested_markup.create_data_loss_collecting_callback(data_losses))
		if title then text = "#+title: " .. title:gsub("\n", " ") .. "\n\n" .. text end
		return results.deliver_later(event_loop, callback, results.success_with_data_losses(text .. "\n", data_losses))
	end }
end

return M
