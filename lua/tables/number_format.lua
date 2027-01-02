-- How a cell of a spreadsheet is written: the codes for that of Excel (ECMA-376, part 1, 18.8.31).
--
--   number_format.code(id) -> the code that every program knows by that number without the file saying it (18.8.30), or nil
--   number_format.is_moment(code): whether the numbers that it writes are moments. "[h]:mm" is a time that something takes, and so a number
--   number_format.write(code, value) -> the text and its color, or nil; or nil if it's written as it is: also where a code says what isn't known here, which are fractions, conditions,
--     and other signs between the digits
--
-- A date whose order is left to each country is written as 2024-01-31, and months and days have English names, as nobody says which country the reader is from.
local days = require("times.days")
local tables = require("tables.table")

local M = {}

--: local Value = tables.Value
-- A part of a code. is: "text": as it stands. "digits": the only one: whole, after, optional: how many digits before and after the point, and how many of these are left out at the end if they are 0; power: the sign and the digits of E+00
--   "date": letters: such as "yyyy". "itself": the text of the cell. "percent": its sign
--: Part = { discriminator = String, text = String }
--: Digits = { whole = Number, after = Number, optional = Number, has_thousands = Boolean, scale = Number, power = Optional(Number), has_plus = Boolean }
--: Section = { parts = List(Part), digits = Optional(Digits), is_moment = Boolean, has_half_days = Boolean, percents = Number, color = Optional(Number), is_known = Boolean, is_elapsed = Boolean }

local KNOWN = { [1] = "0", [2] = "0.00", [3] = "#,##0", [4] = "#,##0.00", [9] = "0%", [10] = "0.00%", [11] = "0.00E+00", [12] = "# ?/?", [13] = "# ??/??", [14] = "yyyy-mm-dd", [15] = "d-mmm-yy", [16] = "d-mmm", [17] = "mmm-yy", [18] = "h:mm AM/PM", [19] = "h:mm:ss AM/PM",
	[20] = "h:mm", [21] = "h:mm:ss", [22] = "yyyy-mm-dd h:mm", [37] = "#,##0;(#,##0)", [38] = "#,##0;[Red](#,##0)", [39] = "#,##0.00;(#,##0.00)", [40] = "#,##0.00;[Red](#,##0.00)", [45] = "mm:ss", [46] = "[h]:mm:ss", [48] = "##0.0E+0", [49] = "@" }
--: is(KNOWN, Map(Number, String))
local COLORS = { black = 0xff000000, blue = 0xff0000ff, cyan = 0xff00ffff, green = 0xff008000, magenta = 0xffff00ff, red = 0xffff0000, white = 0xffffffff, yellow = 0xffffff00 } --: is(COLORS, Map(String, Number))
local MONTHS = { "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December" }
local DAYS = { "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday" }

function M.code(id)
	--: is(id, Number)
	--: returns(Optional(String))
	local known = KNOWN[id]
	if known then return known end
	-- Dates of East Asian countries, each in its own way.
	if id >= 27 and id <= 31 or id == 36 or id >= 50 and id <= 54 or id >= 57 and id <= 58 then return "yyyy-mm-dd" end
	if id >= 32 and id <= 35 or id >= 55 and id <= 56 then return "h:mm:ss" end
	return nil
end

local function read_section(code)
	--: is(code, String)
	--: returns(Section)
	local section = { parts = {}, digits = nil, is_moment = false, has_half_days = false, percents = 0, color = nil, is_known = true, is_elapsed = false } --: is(section, Section)
	local at, pattern, parts = 1, "", section.parts
	-- Where the digits are among the parts, 0 as long as there are none; and whether something stands behind them.
	local digits_at = 0
	local function add(is, text)
		--: is(is, String); is(text, String)
		--: returns()
		local last = parts[#parts]
		if is == "text" and last and last.discriminator == "text" then last.text = last.text .. text else parts[#parts + 1] = { discriminator = is, text = text } end
	end
	while at <= #code do
		local one = code:sub(at, at)
		local power, elapsed, bracket = code:match("^[eE][%+%-]0+", at), code:match("^%[([hHmMsS]+)%]", at), code:match("^%[([^%]]*)%]", at)
		local half = code:match("^[aA][mM]/[pP][mM]", at) or code:match("^[aA]/[pP]", at)
		local letters = code:match("^[yY]+", at) or code:match("^[mM]+", at) or code:match("^[dD]+", at) or code:match("^[hH]+", at) or code:match("^[sS]+", at)
		if one == '"' then
			local ends = code:find('"', at + 1, true) or #code + 1
			add("text", code:sub(at + 1, ends - 1))
			at = ends + 1
		elseif one == "\\" then
			local letter = code:match("^[%z\1-\127\194-\244][\128-\191]*", at + 1) or ""
			add("text", letter)
			at = at + 1 + #letter
		-- As wide as a letter, or as often as there is room.
		elseif one == "_" or one == "*" then
			local letter = code:match("^[%z\1-\127\194-\244][\128-\191]*", at + 1) or ""
			if one == "_" and #parts > 0 then add("text", " ") end
			at = at + 1 + #letter
		elseif elapsed then
			section.is_elapsed = true
			add("elapsed", elapsed:lower())
			at = at + #elapsed + 2
		elseif bracket then
			local color, sign = COLORS[bracket:lower()], bracket:match("^%$([^%-]*)")
			if color then section.color = color elseif sign then if sign ~= "" then add("text", sign) end elseif bracket:find("^[<>=]") then section.is_known = false end
			at = at + #bracket + 2
		elseif power then
			pattern = pattern .. power
			at = at + #power
		elseif half then
			section.has_half_days = true
			add("half", half)
			at = at + #half
		elseif one:find("[0#%?]") or (one == "." or one == ",") and digits_at > 0 and digits_at == #parts then
			if digits_at == 0 then
				add("digits", "")
				digits_at = #parts
			elseif digits_at ~= #parts then section.is_known = false end
			pattern = pattern .. one
			at = at + 1
		elseif one == "." and code:find("^%.[0#%?]", at) then
			-- After seconds these are parts of one.
			local last = parts[#parts]
			if last and (last.discriminator == "date" or last.discriminator == "elapsed") and last.text:find("s") then at = at + #(code:match("^%.[0#%?]+", at) or ".")
			else
				if digits_at ~= 0 then section.is_known = false end
				add("digits", "")
				digits_at, pattern, at = #parts, pattern .. ".", at + 1
			end
		elseif one == "%" then
			section.percents = section.percents + 1
			add("text", "%")
			at = at + 1
		elseif one == "@" then
			add("itself", "")
			at = at + 1
		elseif code:find("^[gG][eE][nN][eE][rR][aA][lL]", at) then
			add("itself", "")
			at = at + 7
		elseif letters then
			section.is_moment = true
			add("date", letters:lower())
			at = at + #letters
		elseif one == "/" and pattern ~= "" then
			section.is_known = false
			at = at + 1
		else
			local letter = code:match("^[%z\1-\127\194-\244][\128-\191]*", at) or one
			add("text", letter)
			at = at + #letter
		end
	end
	if section.is_elapsed then section.is_moment = false end
	-- "m" is a minute next to hours or seconds.
	local before = nil
	--: is(before, Optional(Part))
	for _, part in ipairs(parts) do
		if part.discriminator == "date" or part.discriminator == "elapsed" then
			local own = before
			if own then
				local first, second = own.text:sub(1, 1), part.text:sub(1, 1)
				if second == "m" and first == "h" and #part.text <= 2 and part.discriminator == "date" then part.text = part.text == "m" and "i" or "ii"
				elseif second == "s" and first == "m" and #own.text <= 2 and own.discriminator == "date" then own.text = own.text == "m" and "i" or "ii" end
			end
			before = part
		end
	end
	if pattern ~= "" then
		local main, sign, power = pattern:match("^(.-)[eE]([%+%-])(0+)$")
		main = main or pattern
		local whole, after = main:match("^([^%.]*)%.?(.*)$")
		whole, after = whole or "", after or ""
		local scale = #(whole:match(",*$") or "") + #(after:match(",*$") or "")
		if after:find("%.") then section.is_known = false end
		local least = whole:gsub(",", ""):match("0.*$") or ""
		section.digits = { whole = #least, after = #after:gsub(",", ""), optional = #(after:gsub(",", ""):match("[#%?]*$") or ""), has_thousands = whole:find("[0#%?],+[0#%?]") ~= nil, scale = scale, power = power and #power or nil, has_plus = sign == "+" }
	end
	return section
end

local sections_of = {}
--: is(sections_of, Map(String, List(Section)))
local function sections(code)
	--: is(code, String)
	--: returns(List(Section))
	local known = sections_of[code]
	if known then return known end
	local all, from, at = {}, 1, 1
	--: is(all, List(Section))
	while at <= #code + 1 do
		local one = code:sub(at, at)
		if one == '"' then at = code:find('"', at + 1, true) or #code
		elseif one == "\\" or one == "_" or one == "*" then at = at + 1
		elseif one == "[" then at = code:find("]", at, true) or at
		elseif one == ";" or one == "" then
			all[#all + 1] = read_section(code:sub(from, at - 1))
			from = at + 1
		end
		at = at + 1
	end
	sections_of[code] = all
	return all
end

function M.is_moment(code)
	--: is(code, String)
	--: returns(Boolean)
	local first = sections(code)[1]
	return first ~= nil and first.is_moment
end

-- With so many digits after the point.
local function fixed(number, after)
	--: is(number, Number); is(after, Number)
	--: returns(String)
	local text = ("%.0f"):format(number * 10 ^ after)
	if after == 0 then return text end
	text = ("0"):rep(after + 1 - #text) .. text
	return text:sub(1, -after - 1) .. "." .. text:sub(-after)
end

local function digits_of(number, how)
	--: is(number, Number); is(how, Digits)
	--: returns(String)
	local power = nil
	--: is(power, Optional(Number))
	local wanted = how.power
	if wanted then
		power = number == 0 and 0 or math.floor(math.log10(number) + 1e-12)
		number = number / 10 ^ power
		if tonumber(fixed(number, how.after)) == 10 then number, power = 1, power + 1 end
	end
	number = number / 1000 ^ how.scale
	-- As Excel, which rounds what a person sees as half up, although 1.005 is a little less in binary.
	local text = fixed(number + (number < 1e15 and number * 2 ^ -52 or 0), how.after)
	local whole, after = text:match("^(%d+)%.?(%d*)$")
	if not whole or not after then return text end
	for _ = 1, how.optional do if after:sub(-1) == "0" then after = after:sub(1, -2) end end
	if how.whole == 0 and whole == "0" then whole = "" end
	whole = ("0"):rep(how.whole - #whole) .. whole
	if how.has_thousands then
		local head = #whole % 3
		whole = (whole:sub(1, head) .. whole:sub(head + 1):gsub("(%d%d%d)", ",%1")):gsub("^,", "")
	end
	local out = whole .. (after ~= "" and "." .. after or "")
	if power and wanted then out = out .. "E" .. (power < 0 and "-" or how.has_plus and "+" or "") .. ("0"):rep(wanted - #("%d"):format(math.abs(power))) .. ("%d"):format(math.abs(power)) end
	return out
end

local function date_part(letters, moment, has_half_days)
	--: is(letters, String); is(moment, String); is(has_half_days, Boolean)
	--: returns(String)
	local function number(from, to)
		--: is(from, Number); is(to, Number)
		--: returns(Number)
		return tonumber(moment:sub(from, to)) or 0
	end
	local first, count = letters:sub(1, 1), #letters
	if first == "y" then return count <= 2 and moment:sub(3, 4) or moment:sub(1, 4) end
	if first == "m" then
		local name = MONTHS[number(6, 7)] or ""
		if count >= 5 then return name:sub(1, 1) elseif count == 4 then return name elseif count == 3 then return name:sub(1, 3) end
	end
	if first == "d" and count >= 3 then
		local name = DAYS[(days.day_number_from_date(number(1, 4), number(6, 7), number(9, 10)) + 4) % 7 + 1] or ""
		return count == 3 and name:sub(1, 3) or name
	end
	local value = first == "m" and number(6, 7) or first == "d" and number(9, 10) or first == "h" and number(12, 13) or first == "i" and number(15, 16) or number(18, 19)
	if first == "h" and has_half_days then value = (value + 11) % 12 + 1 end
	if count == 1 then return ("%d"):format(value) end
	return ("%02d"):format(value)
end

function M.write(code, value)
	--: is(code, String); is(value, Value)
	--: returns(Optional(String), Optional(Number))
	local all = sections(code)
	local section, number, moment, text = all[1], 0, "", nil
	--: is(section, Optional(Section)); is(number, Number); is(moment, String); is(text, Optional(String))
	if type(value) == "number" then
		number = math.abs(value)
		local has_sign = value < 0
		if value < 0 and #all >= 2 then section, has_sign = all[2], false elseif value == 0 and #all >= 3 then section = all[3] end
		if has_sign then text = "-" end
	elseif type(value) == "string" then
		section = all[4]
		if not section then return nil, nil end
	elseif type(value) == "table" then
		if value.discriminator == "moment" then moment = value.text else return nil, nil end
	else return nil, nil end
	if not section or not section.is_known then return nil, nil end
	if type(value) == "table" and not section.is_moment or type(value) == "number" and section.is_moment then return nil, nil end
	local out = { text or "" }
	--: is(out, List(String))
	local seconds = math.floor(number * 86400 + 0.5)
	for _, part in ipairs(section.parts) do
		if part.discriminator == "text" then out[#out + 1] = part.text
		elseif part.discriminator == "itself" then out[#out + 1] = type(value) == "number" and tables.text(number) or tables.text(value)
		elseif part.discriminator == "digits" then
			local how = section.digits
			if how then out[#out + 1] = digits_of(number * 100 ^ section.percents, how) end
		elseif part.discriminator == "elapsed" then
			local first = part.text:sub(1, 1)
			local count = math.floor(seconds / (first == "h" and 3600 or first == "m" and 60 or 1))
			out[#out + 1] = ("0"):rep(#part.text - #("%d"):format(count)) .. ("%d"):format(count)
		elseif part.discriminator == "half" then
			local is_after = (tonumber(moment:sub(12, 13)) or 0) >= 12
			local halves = part.text
			out[#out + 1] = #halves == 3 and (is_after and "P" or "A") or is_after and "PM" or "AM"
		else
			-- What is left of an elapsed time: minutes and seconds.
			local own = moment
			if own == "" then own = ("1970-01-01T00:%02d:%02d"):format(math.floor(seconds / 60) % 60, seconds % 60) end
			out[#out + 1] = date_part(part.text, own, section.has_half_days)
		end
	end
	return table.concat(out), section.color
end

return M
