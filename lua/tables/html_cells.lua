-- Cells that another program copied as HTML: a spreadsheet, or a browser from a page. It can come from anybody: it's only read as text, nothing in it runs and nothing is loaded.
--
--   copied_page.read(text) -> Cells, or nil if it isn't just one table. A cell that covers several has its value in the first of them, the others are empty
--     rows: as long as each other. typed: those that are as if somebody had typed them, by row and column; the others have the type that is meant, such as "007" from a spreadsheet as a text
local days = require("times.days")
local json = require("web.json")
local tables = require("tables.table")
local tags = require("documents.source_mapped_xml")

local M = {}

--: Cells = { rows = List(List(tables.Value)), is_typed_input = List(Map(Number, Boolean)) }

local MOST_BYTES, MOST_CELLS, WIDEST = 2 ^ 24, 100000, 1000

local function set(text)
	--: is(text, String)
	--: returns(Set(String))
	local all = {} --: is(all, Set(String))
	for one in text:gmatch("%S+") do all[one] = true end
	return all
end
local UNSEEN = set("script style template head title noscript textarea select iframe object svg")
local BLOCKS = set("address article aside blockquote caption dd div dl dt figure footer form h1 h2 h3 h4 h5 h6 header hr li main nav ol p pre section table tr ul")
local PARTS = set("thead tbody tfoot")

local function is_seen(element)
	--: is(element, tags.SourceElement)
	--: returns(Boolean)
	local style = element.attributes.style
	return not UNSEEN[element.name] and element.attributes.hidden == nil and not (style and style:lower():find("display%s*:%s*none"))
end

local function text_of(source, element, is_left_out)
	--: is(source, String); is(element, tags.SourceElement); is(is_left_out, Function({ tags.SourceElement }, { Boolean }))
	--: returns(String)
	local out = {} --: is(out, List(String))
	local function add(one)
		--: is(one, String)
		--: returns()
		out[#out + 1] = one:gsub("[ \t\r\n\f]+", " ")
	end
	local function walk(own)
		--: is(own, tags.SourceElement)
		--: returns()
		for _, node in ipairs(own.child_nodes) do
			if node.discriminator == "text" then tags.decode_text_segments(source, node.start_byte, node.end_byte, true, add)
			elseif node.name == "br" then out[#out + 1] = "\n"
			elseif is_seen(node) and not is_left_out(node) then
				local is_block = BLOCKS[node.name]
				if is_block then out[#out + 1] = "\0" end
				walk(node)
				if is_block then out[#out + 1] = "\0" elseif node.name == "td" or node.name == "th" then out[#out + 1] = " " end
			end
		end
	end
	walk(element)
	-- Spaces that can't break a line are how an empty cell or an indentation is written.
	local all = table.concat(out):gsub("\194\160", " ")
	return (all:gsub(" *(%z) *", "%1"):gsub("%z+", "\0"):gsub("^%z", ""):gsub("%z$", ""):gsub("%z", "\n"):gsub("^[ \n]+", ""):gsub("[ \n]+$", ""))
end

-- LibreOffice says the number itself in sdval, also of a date, where only what is shown makes sense elsewhere. So it's taken if it has the digits that are shown, but for the last, which can be rounded.
local function number_of(said, shown)
	--: is(said, String); is(shown, String)
	--: returns(Optional(Number))
	local number = tonumber(said)
	if not number or number ~= number or math.abs(number) == math.huge or shown:find("[/:]") then return nil end
	local function digits(text)
		--: is(text, String)
		--: returns(String)
		return (text:gsub("[eE].*$", ""):gsub("%D", ""):gsub("^0+", ""):gsub("0+$", ""))
	end
	local seen, own = digits(shown), digits(("%.15g"):format(number))
	if not shown:find("%d") or own:sub(1, #seen - 1) ~= seen:sub(1, #seen - 1) then return nil end
	return number
end

-- A date's sdval is the number of days since 1899-12-30. What is shown can be ambiguous, such as 1/2/2026, so it only confirms that this is a date: it has to contain the year, the day, and the month as a number or a name.
local function date_of(said, shown)
	--: is(said, String); is(shown, String)
	--: returns(Optional(String))
	local number = tonumber(said)
	-- Before March 1900, spreadsheets disagree.
	if not number or not (number >= 61 and number < 2958466) then return nil end
	local seconds = math.floor(number * 86400 + 0.5)
	local year, month, day = days.date_from_day_number(days.day_number_from_date(1899, 12, 30) + math.floor(seconds / 86400))
	local has = {} --: is(has, Map(Number, Boolean))
	for digits in shown:gmatch("%d+") do has[tonumber(digits) or 0] = true end
	if not (has[year] or has[year % 100]) or not has[day] or not (has[month] or shown:find("[^%d%s%p]")) then return nil end
	local rest = seconds % 86400
	return ("%04d-%02d-%02d"):format(year, month, day) .. (rest > 0 and (" %02d:%02d:%02d"):format(math.floor(rest / 3600), math.floor(rest / 60) % 60, rest % 60) or "")
end

local function span_of(cell, name)
	--: is(cell, tags.SourceElement); is(name, String)
	--: returns(Number)
	local count = tonumber(((cell.attributes[name] or ""):match("^%s*(%d+)"))) or 1
	return math.max(1, math.min(WIDEST, count))
end

function M.read(text)
	--: is(text, String)
	--: returns(Optional(Cells))
	if #text > MOST_BYTES or not json.is_utf8(text) then return nil end
	local top = tags.parse(text, "HTML")
	if not top then return nil end
	local own, count = nil, 0 --: is(own, Optional(tags.SourceElement))
	local outside = text_of(text, top, function(element)
		if element.name ~= "table" then return false end
		own, count = element, count + 1
		return true
	end)
	local table_ = own
	if not table_ or count ~= 1 or outside ~= "" then return nil end

	-- Excel names its formats in a style sheet; "@" is the one for texts.
	local are_texts = {} --: is(are_texts, Set(String))
	for name, rules in text:gmatch("%.([%w_-]+)%s*(%b{})") do if rules:find("mso%-number%-format:%s*[\"']?\\@") then are_texts[name] = true end end

	local lines = {} --: is(lines, List(tags.SourceElement))
	local function gather(element)
		--: is(element, tags.SourceElement)
		--: returns()
		for _, one in ipairs(tags.list_child_elements(element, nil)) do
			if one.name == "tr" then if is_seen(one) then lines[#lines + 1] = one end elseif PARTS[one.name] then gather(one) end
		end
	end
	gather(table_)

	-- taken: for how many more rows a cell from above covers a column
	local rows, typed, taken, wide, cells = {}, {}, {}, 0, 0
	--: is(rows, List(List(tables.Value))); is(typed, List(Map(Number, Boolean))); is(taken, Map(Number, Number))
	for i, line in ipairs(lines) do
		local row, by_hand, at = {}, {}, 1
		--: is(row, List(tables.Value)); is(by_hand, Map(Number, Boolean))
		local function pass()
			while (taken[at] or 0) > 0 do
				row[at], taken[at], at = tables.NOTHING, (taken[at] or 0) - 1, at + 1
			end
		end
		for _, cell in ipairs(tags.list_child_elements(line, nil)) do
			if cell.name == "td" or cell.name == "th" then
				pass()
				local shown, attributes = text_of(text, cell, function() return false end), cell.attributes
				local is_text = (attributes.sdnum or ""):find(";@$") or (attributes.style or ""):find("mso%-number%-format:%s*[\"']?\\@")
				for name in (attributes.class or ""):gmatch("%S+") do is_text = is_text or are_texts[name] end
				local number = attributes.sdval and not is_text and number_of(attributes.sdval, shown)
				if attributes.sdval and not is_text and not number then shown = date_of(attributes.sdval, shown) or shown end
				-- A page mustn't bring formulas, which can load something from the network. An apostrophe is meant here, too.
				local is_typed = not is_text and not number and shown ~= "" and not shown:find("^%s*[='+@]")
				local value = number or shown --: is(value, tables.Value)
				if shown == "" then value = tables.NOTHING end
				local down = span_of(cell, "rowspan")
				for k = 1, span_of(cell, "colspan") do
					if k == 1 then row[at], by_hand[at] = value, is_typed or nil else row[at] = tables.NOTHING end
					taken[at] = down - 1
					at = at + 1
				end
				cells = cells + 1
				if at > WIDEST or cells > MOST_CELLS then return nil end
			end
		end
		pass()
		rows[i], typed[i], wide = row, by_hand, math.max(wide, #row)
	end
	if wide == 0 or wide * #rows > MOST_CELLS then return nil end
	for _, row in ipairs(rows) do for k = #row + 1, wide do row[k] = tables.NOTHING end end
	return { rows = rows, is_typed_input = typed }
end

return M
