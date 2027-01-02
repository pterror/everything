-- The tables of a spreadsheet of Excel (xlsx; ECMA-376, part 1), changed in place: only the cells that are others then.
--
--   xlsx.tables({ tools, look, has_names }) -> a table.Tables: one for each sheet. tools: those of files.formats.zip. look(told): tells the file, a file.File, as it is now
--     has_names: whether the first row of each has the names of the columns. nil: guessed
--
-- A row's key is its number, and those between others that have nothing in them are told, too. A sheet is unpacked from its beginning on, as far as somebody asks for its rows, and is kept as text; so are the texts that cells share.
-- No row can be removed or come before another: whatever speaks of the rows below it, such as formulas, would have to change with it. Nothing here calculates: once a cell changes, no formula of the file has a
-- result any more until a program has calculated all of them again, which Excel and LibreOffice do when they open it. They believe results that are there, even where the file says that they are old. A formula that others share, or that fills several cells, can't be changed.
-- A moment can only be written where a cell is one already or, in a new row, where the file has a look for moments.
-- Looks are those of the cells. What is told as left out are lines around cells, fonts and their sizes, looks of whole rows and columns without a cell, and what `Shape.left_out` says of a sheet.
local days = require("times.days")
local archives = require("documents.archive")
local files = require("files.file")
local number_format = require("tables.number_format")
local results = require("results")
local tables = require("tables.table")
local tags = require("documents.source_mapped_xml")
local walked = require("tables.sequential_table")
local zips = require("files.formats.zip")

local M = {}

--: local Value = tables.Value
--: local Element = tags.SourceElement
--: Options = { dependencies = zips.ZipFormatDependencies, get_current_file = Function({ results.ResultCallback(files.File) }, { results.Operation }), has_names = Optional(Boolean) }
--: is_data_type(Options)
-- number: which of the workbook's sheets it is, also counting those that have no rows
--: Sheet = { name = String, path = String, is_hidden = Boolean, number = Number }
-- code: how its number is written. seen: what of that is the same for all its values
--: CellLook = { code = Optional(String), is_moment = Boolean, seen = tables.CellStyle }
-- What is read from the beginning on: the texts that cells share. is_over: there are no more
--: Shared = { list = List(String), is_over = Boolean, trouble = Optional(results.ErrorResult), ensure = walked.Ensure }
-- looks: by the number that a cell has. starts_1904: which day is 0. parts: the text of those that were read whole, and "main": the path of the workbook
-- styles: the path of the part with the looks. new_looks: those that are to be added there, by the number of their format
--: Book = { styles = String, new_looks = Map(Number, Number), file = files.File, archive = archives.ZipArchive, sheets = List(Sheet), at_first = Optional(String), shared = Shared, looks = Map(Number, CellLook), starts_1904 = Boolean, parts = Map(String, String) }
-- Where a cell is in a text, from its first byte to its last. shared: the text that isn't known yet.
--: Cell = { column = Number, from = Number, to = Number, look = Number, value = Value, is_shared = Boolean, shared = Optional(Number) }
-- A row in a text: from: its tag, inner: behind that, to: its last byte. is_single: it has no end tag
--: Line = { from = Number, inner = Number, to = Number, number = Number, is_single = Boolean, is_hidden = Boolean, points = Optional(Number), is_high_fixed = Boolean }

local KINDS = { "text", "number", "boolean", "nothing", "moment", "formula" } --: is(KINDS, List(tables.ValueType))
local DAY = 86400
local BLOCK, PIECE = 64, 2 ^ 18
-- How many rows are looked at for how many columns there are, and whether the first has their names.
local GUESSED_BY = 64
-- 18.8.27 and the most that Excel can have.
local MOST_ROWS = 1048576
local ELSEWHERE = "shared formula"

local function column_of(reference)
	--: is(reference, String)
	--: returns(Number)
	local column = 0
	for i = 1, #reference do column = column * 26 + (reference:byte(i) or 64) - 64 end
	return column
end

-- 18.17.4.1: Excel counts a 29th of February 1900, which there never was.
local function moment_of(serial, starts_1904)
	--: is(serial, Number); is(starts_1904, Boolean)
	--: returns(Value)
	local seconds = math.floor(serial * DAY + 0.5)
	local day_number, rest = math.floor(seconds / DAY), seconds % DAY
	local first = starts_1904 and days.day_number_from_date(1904, 1, 1) or days.day_number_from_date(1899, 12, 30) + (day_number < 60 and 1 or 0)
	local year, month, day = days.date_from_day_number(first + day_number)
	return { discriminator = "moment", text = ("%04d-%02d-%02dT%02d:%02d:%02d"):format(year, month, day, math.floor(rest / 3600), math.floor(rest / 60) % 60, rest % 60) }
end
local function serial_of(text, starts_1904)
	--: is(text, String); is(starts_1904, Boolean)
	--: returns(Optional(Number))
	local year, month, day, hour, minute, second = text:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)T(%d%d):(%d%d):(%d%d)$")
	if not year then return nil end
	local serial_day = days.day_number_from_date(tonumber(year) or 0, tonumber(month) or 0, tonumber(day) or 0) - (starts_1904 and days.day_number_from_date(1904, 1, 1) or days.day_number_from_date(1899, 12, 30))
	if not starts_1904 and serial_day <= 60 then serial_day = serial_day - 1 end
	if serial_day < 0 then return nil end
	return serial_day + ((tonumber(hour) or 0) * 3600 + (tonumber(minute) or 0) * 60 + (tonumber(second) or 0)) / DAY
end

local function top_of(text)
	--: is(text, String)
	--: returns(Optional(Element))
	local tree = tags.parse(text, "XML")
	return tree and tags.list_child_elements(tree, nil)[1]
end
-- 22.9.2.19: signs that XML can't have are written as "_x000D_".
local function plain(text)
	--: is(text, String)
	--: returns(String)
	text = tags.decode_character_references(text, false)
	if not text:find("_x", 1, true) then return text end
	return (text:gsub("_x(%x%x%x%x)_", function(code)
		local number = tonumber(code, 16) or 0
		if number >= 0xD800 and number <= 0xDFFF then return nil end
		return tags.decode_character_references("&#x" .. code .. ";", false)
	end))
end
-- The letters of a text with several looks, without how it's spoken.
local function said(text)
	--: is(text, String)
	--: returns(String)
	local only = text:match("^%s*<t[^>]*>([^<]*)</t>%s*$")
	if only then return plain(only) end
	local out = {}
	--: is(out, List(String))
	for one in text:gsub("<rPh.-</rPh>", ""):gmatch("<t[%s>][^<]*") do
		-- Without its tag, of which the ">" belongs to what was found if it has no attributes.
		if type(one) == "string" then out[#out + 1] = plain((one:gsub("^<t[^>]*>", ""))) end
	end
	return table.concat(out)
end

-- A text with tags as Excel writes it: without a prefix before the names, comments and CDATA. Only then rows and cells are found by looking for their tags, which is many times as fast as a tree.
local function simple(text)
	--: is(text, String)
	--: returns(String)
	if text:find("<!", 1, true) then
		text = text:gsub("<!%-%-.-%-%->", ""):gsub("<!%[CDATA%[(.-)%]%]>", function(inner) return type(inner) == "string" and tags.escape_text(inner) or nil end)
	end
	if text:find("<%w+:") then text = text:gsub("<%w+:", "<"):gsub("</%w+:", "</") end
	return text
end
-- The same text, byte for byte, with nothing where comments are; nil if it isn't simple even then.
local function without_comments(text)
	--: is(text, String)
	--: returns(Optional(String))
	if text:find("<!", 1, true) then text = text:gsub("<!%-%-.-%-%->", function(one) return type(one) == "string" and (" "):rep(#one) or nil end) end
	if text:find("<!", 1, true) or not text:find("<worksheet[%s>]") then return nil end
	return text
end

-- The next row of a text of which all tags are simple. nil: there is none, or it isn't whole.
local function next_line(text, at, last)
	--: is(text, String); is(at, Number); is(last, Number)
	--: returns(Optional(Line))
	local from, tag_end, inner = text:find("<row([%s/>][^>]*)", at)
	if not from or not tag_end or type(inner) ~= "string" then return nil end
	-- "<row>": its end is what was found.
	local is_bare = inner:sub(1, 1) == ">"
	local tag_to = is_bare and from + 4 or tag_end + 1
	if is_bare then inner = "" end
	if text:sub(tag_to, tag_to) ~= ">" then return nil end
	local to, is_single = tag_to, inner:sub(-1) == "/"
	if not is_single then
		local _, ends = text:find("</row%s*>", tag_to)
		if not ends then return nil end
		to = ends
	end
	return { from = from, inner = tag_to + 1, to = to, number = tonumber(inner:match('%sr=["\'](%d+)') or "") or last + 1, is_single = is_single, is_hidden = inner:find('%shidden=["\'][1t]') ~= nil, points = tonumber(inner:match('%sht=["\']([%d%.]+)') or ""), is_high_fixed = inner:find('%scustomHeight=["\'][1t]') ~= nil }
end

local function is_for_moments(book, look)
	--: is(book, Book); is(look, Number)
	--: returns(Boolean)
	local own = book.looks[look]
	return own ~= nil and own.is_moment
end

local function cells_of(book, text, line)
	--: is(book, Book); is(text, String); is(line, Line)
	--: returns(List(Cell))
	local cells, at, last, shared = {}, line.inner, 0, book.shared
	--: is(cells, List(Cell))
	while not line.is_single do
		local from, tag_end, how = text:find("<c([%s/>][^>]*)", at)
		if not from or not tag_end or type(how) ~= "string" or from > line.to then break end
		if how:sub(1, 1) == ">" then how, tag_end = "", from + 2 else tag_end = tag_end + 1 end
		local reference = how:match('%sr=["\'](%u+)')
		local column, look, kind = reference and column_of(reference) or last + 1, tonumber(how:match('%ss=["\'](%d+)') or "") or 0, how:match('%st=["\'](%a+)') or "n"
		local to, value, wanted, is_shared = tag_end, tables.NOTHING, nil, false
		--: is(wanted, Optional(Number))
		last = column
		if how:sub(-1) ~= "/" then
			local close = text:find("</c>", tag_end, true) or line.to
			local inner = text:sub(tag_end + 1, close - 1)
			to = close + 3
			local raw = inner:match("<v[^>]*>([^<]*)</v>")
			if kind == "inlineStr" then value = said(inner:match("<is>(.*)</is>") or "")
			elseif raw then
				if kind == "s" then
					local index = (tonumber(raw) or -1) + 1
					value = shared.list[index] or ""
					if not shared.list[index] then wanted = index end
				elseif kind == "b" then value = raw == "1"
				elseif kind == "d" then
					local moment = { discriminator = "moment", text = #raw == 10 and raw .. "T00:00:00" or raw:sub(1, 19) } --: is(moment, Value)
					value = moment
				elseif kind == "n" then
					local number = tonumber(raw) or 0
					value = number >= 0 and is_for_moments(book, look) and moment_of(number, book.starts_1904) or number
				else value = plain(raw) end
			end
			local formula, source = inner:match("<f([^>]*)>([^<]*)")
			if formula and source then
				local how_shared = formula:match('%st=["\'](%a+)')
				is_shared = how_shared == "shared" or how_shared == "array" or how_shared == "dataTable"
				if formula:sub(-1) == "/" then source = "" end
				local result = nil --: is(result, Optional(Value))
				if raw then result = value end
				local made = { discriminator = "formula", source = source ~= "" and plain(source) or ELSEWHERE, cached_value = result } --: is(made, Value)
				value = made
			end
		end
		cells[#cells + 1] = { column = column, from = from, to = to, look = look, value = value, is_shared = is_shared, shared = wanted }
		at = to + 1
	end
	return cells
end

local PLAIN = {} --: is(PLAIN, tables.CellStyle)
local function look_of(book, cell)
	--: is(book, Book); is(cell, Cell)
	--: returns(tables.CellStyle)
	local own = book.looks[cell.look]
	if not own then return PLAIN end
	local code, seen = own.code, own.seen
	if not code then return seen end
	local value = cell.value
	if type(value) == "table" then if value.discriminator == "formula" then value = tables.value_or_nothing(value.cached_value) else code = own.code end end
	local text, ink = number_format.write(code or "", value)
	return { text = text, format = code, fill = seen.fill, ink = ink or seen.ink, is_bold = seen.is_bold, is_slanted = seen.is_slanted, align = seen.align, upright = seen.upright, is_wrapped = seen.is_wrapped }
end

-- usual: how high rows are of which nothing is said, in points
local function row_of(book, cells, line, usual)
	--: is(book, Book); is(cells, List(Cell)); is(line, Line); is(usual, Number)
	--: returns(tables.Row)
	local values, looks, last, has_looks = {}, {}, 0, false
	--: is(values, List(Value)); is(looks, List(tables.CellStyle))
	for _, one in ipairs(cells) do
		local look = book.looks[one.look]
		-- Many files have looks without anything to see in them, up to the last column that there can be.
		if tables.get_value_type(one.value) ~= "nothing" or look and look.seen.fill then last = math.max(last, one.column) end
	end
	for i = 1, last do values[i], looks[i] = tables.NOTHING, PLAIN end
	for _, one in ipairs(cells) do
		if one.column <= last then
			local look = look_of(book, one)
			has_looks = has_looks or look ~= PLAIN
			values[one.column], looks[one.column] = one.value, look
		end
	end
	return { key = ("%d"):format(line.number), number = line.number, values = values, cell_styles = has_looks and looks or nil, is_hidden = line.is_hidden or nil, height_in_default_rows = line.points and math.max(0.1, line.points / usual), is_high_fixed = line.is_high_fixed or nil }
end

-- 18.8.27: colors by number, of which the first eight are there twice.
local INDEXED = "000000 FFFFFF FF0000 00FF00 0000FF FFFF00 FF00FF 00FFFF 000000 FFFFFF FF0000 00FF00 0000FF FFFF00 FF00FF 00FFFF 800000 008000 000080 808000 800080 008080 C0C0C0 808080 9999FF 993366 FFFFCC CCFFFF 660066 FF8080 0066CC CCCCFF " ..
	"000080 FF00FF FFFF00 00FFFF 800080 800000 008080 0000FF 00CCFF CCFFFF CCFFCC FFFF99 99CCFF FF99CC CC99FF FFCC99 3366FF 33CCCC 99CC00 FFCC00 FF9900 FF6600 666699 969696 003366 339966 003300 333300 993300 993366 333399 333333"

-- themes: the colors of the file, from 0 on
local function color_of(element, themes)
	--: is(element, Optional(Element)); is(themes, Map(Number, Number))
	--: returns(Optional(Number))
	if not element then return nil end
	local rgb, theme, index = tags.find_attribute_by_local_name(element, "rgb"), tonumber(tags.find_attribute_by_local_name(element, "theme") or ""), tonumber(tags.find_attribute_by_local_name(element, "indexed") or "")
	local color = rgb and tonumber(rgb:sub(-6), 16) or theme and themes[theme] or index and tonumber(INDEXED:sub(index * 7 + 1, index * 7 + 6), 16) or nil
	if not color then return nil end
	-- 18.8.19: how much of the way to white or black, by the lightness of HSL. Going there in RGB is the same for the hue, and for the lightness.
	local tint = tonumber(tags.find_attribute_by_local_name(element, "tint") or "") or 0
	local out = 0xff
	for shift = 16, 0, -8 do
		local one = math.floor(color / 2 ^ shift) % 256
		one = tint < 0 and one * (1 + tint) or one + (255 - one) * tint
		out = out * 256 + math.floor(math.max(0, math.min(255, one)) + 0.5)
	end
	return out
end

local function is_on(element, name)
	--: is(element, Element); is(name, String)
	--: returns(Boolean)
	local own = tags.find_child_element(element, name)
	if not own then return false end
	local value = tags.find_attribute_by_local_name(own, "val")
	return value ~= "0" and value ~= "false"
end

local function read_looks(book, styles, theme)
	--: is(book, Book); is(styles, Element); is(theme, Optional(Element))
	--: returns()
	local themes, codes = {}, {}
	--: is(themes, Map(Number, Number)); is(codes, Map(String, String))
	local parts = theme and tags.find_child_element(theme, "themeElements")
	local scheme = parts and tags.find_child_element(parts, "clrScheme")
	for i, one in ipairs(scheme and tags.list_child_elements(scheme, nil) or {}) do
		local own = tags.list_child_elements(one, nil)[1]
		local color = own and tonumber(tags.find_attribute_by_local_name(own, "lastClr") or tags.find_attribute_by_local_name(own, "val") or "", 16)
		-- The file has dark before light, but they are counted the other way round.
		if color then themes[i <= 4 and (i % 2 == 1 and i or i - 2) or i - 1] = color end
	end
	local function all(name, each)
		--: is(name, String); is(each, String)
		--: returns(List(Element))
		local list = tags.find_child_element(styles, name)
		return list and tags.list_child_elements(list, each) or {}
	end
	for _, one in ipairs(all("numFmts", "numFmt")) do codes[tags.find_attribute_by_local_name(one, "numFmtId") or ""] = tags.find_attribute_by_local_name(one, "formatCode") end
	local fonts, fills = all("fonts", "font"), all("fills", "fill")
	for i, one in ipairs(all("cellXfs", "xf")) do
		local id = tags.find_attribute_by_local_name(one, "numFmtId") or "0"
		local code = codes[id] or number_format.code(tonumber(id) or 0)
		if code and code:lower() == "general" then code = nil end
		local font, fill = fonts[(tonumber(tags.find_attribute_by_local_name(one, "fontId") or "") or 0) + 1], fills[(tonumber(tags.find_attribute_by_local_name(one, "fillId") or "") or 0) + 1]
		local pattern, alignment = fill and tags.find_child_element(fill, "patternFill"), tags.find_child_element(one, "alignment")
		local kind = pattern and tags.find_attribute_by_local_name(pattern, "patternType")
		local own_fill = pattern and kind and kind ~= "none" and kind ~= "gray125" and color_of(tags.find_child_element(pattern, "fgColor"), themes) or nil
		local ink = font and color_of(tags.find_child_element(font, "color"), themes) or nil
		-- Black is what nobody has chosen, and has to be seen on a dark ground, too.
		if ink == 0xff000000 and not own_fill then ink = nil end
		local align, upright, wraps = alignment and tags.find_attribute_by_local_name(alignment, "horizontal"), alignment and tags.find_attribute_by_local_name(alignment, "vertical"), alignment and tags.find_attribute_by_local_name(alignment, "wrapText")
		local seen = { text = nil, fill = own_fill, ink = ink, is_bold = font and is_on(font, "b") or nil, is_slanted = font and is_on(font, "i") or nil, align = align == "left" and "start" or (align == "center" or align == "centerContinuous") and "middle" or align == "right" and "end" or nil, upright = upright == "top" and "top" or (upright == "center" or upright == "justify" or upright == "distributed") and "middle" or nil, is_wrapped = (wraps == "1" or wraps == "true") or nil }
		--: is(seen, tables.CellStyle)
		if not own_fill and not ink and not seen.is_bold and not seen.is_slanted and not seen.align and not seen.upright and not seen.is_wrapped then seen = PLAIN end
		book.looks[i - 1] = { code = code, is_moment = code ~= nil and number_format.is_moment(code), seen = seen }
	end
end

-- The texts that cells share, as far as they were asked for.
local function share(tools, file)
	--: is(tools, results.EventLoop); is(file, Optional(files.File))
	--: returns(Shared)
	local shared, left, at = nil, "", 0
	--: is(shared, Optional(Shared))
	local ensure = walked.reader(tools, function(next_)
		local own = shared
		if not own then return end
		if not file then
			own.is_over = true
			return next_()
		end
		file.read_part({ from_byte = at, byte_count = PIECE }, function(part)
			if part.discriminator ~= "done" then
				own.trouble, own.is_over = part, true
				return next_()
			end
			at = at + #part.value
			own.is_over = #part.value < PIECE
			local text, from, list = left .. part.value, 1, own.list
			-- A tag that is cut in two is looked at again with its other half.
			local has_more = text:find("<!", 1, true) or text:sub(1, 2000):find("<%w+:") ~= nil
			if has_more then
				if not own.is_over then
					left = text
					return next_()
				end
				text = simple(text)
			end
			while true do
				local begins, tag_end = text:find("<si[%s/]*>", from)
				if not begins or not tag_end then break end
				local ends = tag_end
				if text:sub(tag_end - 1, tag_end - 1) == "/" then list[#list + 1] = ""
				else
					local close = text:find("</si>", tag_end, true)
					if not close then break end
					list[#list + 1] = said(text:sub(tag_end + 1, close - 1))
					ends = close + 4
				end
				from = ends + 1
			end
			left = text:sub(from)
			next_()
		end)
	end, function() return shared ~= nil and shared.is_over end)
	local made = { list = {}, is_over = false, trouble = nil, ensure = ensure } --: is(made, Shared)
	shared = made
	return made
end

local function path_from(folder, target)
	--: is(folder, String); is(target, String)
	--: returns(String)
	if target:sub(1, 1) == "/" then return target:sub(2) end
	return folder .. target
end

local function open(options, steps, fail, next_)
	--: is(options, Options); is(steps, results.OperationSequence); is(fail, Function({ results.ErrorResult }, {})); is(next_, Function({ Book }, {}))
	--: returns()
	steps.set_current_operation(options.get_current_file(function(found)
		if found.discriminator ~= "done" then return fail(found) end
		local file = found.value
		steps.set_current_operation(archives.open_zip_file(options.dependencies, file, function(opened)
			if opened.discriminator ~= "done" then return fail(opened) end
			local archive = opened.value
			local parts = {}
			--: is(parts, Map(String, String))
			local function read(path, go_on)
				--: is(path, String); is(go_on, Function({ Optional(Element) }, {}))
				--: returns()
				if not archive.file_by_path[path] then return go_on(nil) end
				steps.set_current_operation(archive.read(path, function(text)
					if text.discriminator ~= "done" then return fail(text) end
					parts[path] = text.value
					go_on(top_of(text.value))
				end))
			end
			read("_rels/.rels", function(links)
				local main = nil
				--: is(main, Optional(String))
				for _, one in ipairs(links and tags.list_child_elements(links, nil) or {}) do if (tags.find_attribute_by_local_name(one, "Type") or ""):find("/officeDocument$") then main = path_from("", tags.find_attribute_by_local_name(one, "Target") or "") end end
				local path = main
				if not path then return fail(results.failed("it isn't an Excel workbook")) end
				local folder = path:match("^(.*/)") or ""
				read(folder .. "_rels/" .. (path:match("[^/]*$") or "") .. ".rels", function(own_links)
					local targets, styles, strings, theme = {}, "", "", ""
					--: is(targets, Map(String, String))
					for _, one in ipairs(own_links and tags.list_child_elements(own_links, nil) or {}) do
						local target, kind = path_from(folder, tags.find_attribute_by_local_name(one, "Target") or ""), tags.find_attribute_by_local_name(one, "Type") or ""
						targets[tags.find_attribute_by_local_name(one, "Id") or ""] = target
						if kind:find("/styles$") then styles = target elseif kind:find("/sharedStrings$") then strings = target elseif kind:find("/theme$") then theme = target end
					end
					read(path, function(workbook)
						local sheets = workbook and tags.find_child_element(workbook, "sheets")
						if not workbook or not sheets then return fail(results.failed("it isn't an Excel workbook")) end
						parts.main = path
						local about, views = tags.find_child_element(workbook, "workbookPr"), tags.find_child_element(workbook, "bookViews")
						local since, view = about and tags.find_attribute_by_local_name(about, "date1904"), views and tags.find_child_element(views, "workbookView")
						local active = tonumber(view and tags.find_attribute_by_local_name(view, "activeTab") or "") or 0
						local book = { styles = styles, new_looks = {}, file = file, archive = archive, sheets = {}, at_first = nil, shared = share(options.dependencies, archive.file_by_path[strings]), looks = {}, starts_1904 = since == "1" or since == "true", parts = parts }
						--: is(book, Book)
						for i, one in ipairs(tags.list_child_elements(sheets, "sheet")) do
							local target, state = targets[tags.find_attribute_by_local_name(one, "id") or ""], tags.find_attribute_by_local_name(one, "state")
							-- One with only a chart has no rows.
							if target and not target:find("chartsheets/", 1, true) then
								local name = tags.find_attribute_by_local_name(one, "name") or ""
								book.sheets[#book.sheets + 1] = { name = name, path = target, is_hidden = state == "hidden" or state == "veryHidden", number = tonumber(tags.find_attribute_by_local_name(one, "sheetId") or "") or i }
								if i == active + 1 then book.at_first = name end
							end
						end
						read(theme, function(colors)
							read(styles, function(looks)
								if looks then read_looks(book, looks, colors) end
								next_(book)
							end)
						end)
					end)
				end)
			end)
		end))
	end))
end

-- A sheet as far as it was read. pieces: its text, each from the beginning of a row to the end of one. at: where the first row of each block is, or the next one after that: which piece, and which byte. last: the number of the last row that was found,
-- count: of the last one with something in it. before, after: what stands before the rows and behind them
--: Mark = { piece = Number, at = Number }
--: Held = { pieces = List(String), marks = List(Mark), last = Number, count = Number, before = String, after = String, is_whole = Boolean, trouble = Optional(results.ErrorResult), ensure = walked.Ensure }
--: extends(Held, walked.FileReading)
local function hold(tools, file)
	--: is(tools, results.EventLoop); is(file, files.File)
	--: returns(Held)
	local held, left, at, is_begun, is_behind = nil, "", 0, false, false
	--: is(held, Optional(Held))
	local ensure = walked.reader(tools, function(next_)
		local own = held
		if not own then return end
		file.read_part({ from_byte = at, byte_count = PIECE }, function(part)
			if part.discriminator ~= "done" then
				own.trouble = part
				return next_()
			end
			at = at + #part.value
			local problem, is_last = files.find_size_error(at), #part.value < PIECE
			if problem then
				own.trouble = results.failed(problem)
				return next_()
			end
			local text = left .. part.value
			if is_behind then own.after, text = own.after .. text, ""
			elseif text:find("<!", 1, true) or not is_begun and text:find("<%w+:") then
				if not is_last then
					left = text
					return next_()
				end
				text = simple(text)
			end
			if not is_begun then
				local _, ends = text:find("<sheetData%s*/?>")
				if not ends and not is_last then
					left = text
					return next_()
				end
				ends = ends or #text
				own.before, text, is_begun = text:sub(1, ends), text:sub(ends + 1), true
			end
			local from, piece, next_cell = 1, #own.pieces + 1, 0
			while true do
				local line = next_line(text, from, own.last)
				if not line then break end
				if line.number <= own.last or line.number > MOST_ROWS then
					own.trouble = results.failed("its row numbers are invalid")
					return next_()
				end
				own.last = line.number
				if line.number > #own.marks * BLOCK then
					local mark = { piece = piece, at = line.from } --: is(mark, Mark)
					for block = #own.marks + 1, math.floor((line.number - 1) / BLOCK) + 1 do own.marks[block] = mark end
				end
				-- A cell with nothing but a look has no end tag.
				if next_cell < line.from then next_cell = text:find("</c>", line.from, true) or math.huge end
				if next_cell < line.to then own.count = line.number end
				from = line.to + 1
			end
			if from > 1 then own.pieces[piece] = text:sub(1, from - 1) end
			left = text:sub(from)
			local close = left:find("</sheetData", 1, true)
			if close then is_behind, own.after, left = true, left:sub(close), "" end
			if is_last then own.is_whole = true end
			next_()
		end)
	end, function() return held ~= nil and (held.is_whole or held.trouble ~= nil) end)
	local made = { pieces = {}, marks = {}, last = 0, count = 0, before = "", after = "", is_whole = false, trouble = nil, ensure = ensure } --: is(made, Held)
	held = made
	return made
end

-- The rows from one number to another, or nil if there is nothing in any from the first on.
local function read_between(tools, book, held, first, last, told)
	--: is(tools, results.EventLoop); is(book, Book); is(held, Held); is(first, Number); is(last, Number); is(told, results.ResultCallback(Optional(List(tables.Row))))
	--: returns(results.Operation)
	tools.schedule(function()
		held.ensure(function() return held.count >= last end, function()
			local trouble = held.trouble
			if trouble and held.count < last then return told(trouble) end
			if first > held.count then return told(results.success(nil)) end
			-- 18.3.1.81
			local usual = math.max(1, tonumber(held.before:match('<sheetFormatPr[^>]-%sdefaultRowHeight="([%d%.]+)"') or "") or 15)
			local function make(is_again)
				--: is(is_again, Boolean)
				--: returns()
				local rows, most, mark = {}, 0, held.marks[math.floor((first - 1) / BLOCK) + 1]
				--: is(rows, List(tables.Row))
				local piece, at, next_number = mark and mark.piece or 1, mark and mark.at or 1, first
				while next_number <= last do
					local text = held.pieces[piece]
					if not text then break end
					local line = next_line(text, at, next_number - 1)
					if line then
						at = line.to + 1
						if line.number > last then break end
						if line.number >= next_number then
							for number = next_number, line.number - 1 do rows[#rows + 1] = { key = ("%d"):format(number), number = number, values = {} } end
							local cells = cells_of(book, text, line)
							for _, one in ipairs(cells) do most = math.max(most, one.shared or 0) end
							rows[#rows + 1] = row_of(book, cells, line, usual)
							next_number = line.number + 1
						end
					else piece, at = piece + 1, 1 end
				end
				local shared = book.shared
				if most > 0 and not is_again and not shared.is_over then
					return shared.ensure(function() return #shared.list >= most end, function()
						local why = shared.trouble
						if why then return told(why) end
						make(true)
					end)
				end
				-- Behind the last one that has something in it.
				while #rows > held.count - first + 1 do rows[#rows] = nil end
				for number = next_number, math.min(last, held.count) do rows[#rows + 1] = { key = ("%d"):format(number), number = number, values = {} } end
				told(results.success(rows))
			end
			make(false)
		end)
	end, tools.now_ms())
	return results.create_operation_sequence().operation
end

-- What a sheet has besides, by the names of its parts (18.3.1.99).
local LEFT_OUT = { { "conditionalFormatting", "conditional formatting" }, { "drawing", "images and charts" }, { "legacyDrawing", "cell notes" }, { "dataValidation", "data validation" }, { "sheetProtection", "sheet protection" }, { "hyperlink", "links" }, { "autoFilter", "a filter" } }
--: is(LEFT_OUT, List(List(String)))
local function shape_of(held)
	--: is(held, Held)
	--: returns(tables.Shape)
	local shape = { column_widths_in_characters = {}, frozen_row_count = 0, columns_in_sight = 0, hidden = {} } --: is(shape, tables.Shape)
	for one in held.before:gmatch("<col%s[^>]*>") do
		if type(one) == "string" then
			local from, to, width = tonumber(one:match('%smin="(%d+)"') or ""), tonumber(one:match('%smax="(%d+)"') or ""), tonumber(one:match('%swidth="([%d%.]+)"') or "")
			local is_hidden = one:find('%shidden="[1t]') ~= nil
			for i = from or 1, math.min(to or 0, 16384) do
				if width then shape.column_widths_in_characters[i] = width end
				if is_hidden then shape.hidden[i] = true end
			end
		end
	end
	local pane = held.before:match("<pane%s[^>]*>")
	if pane and pane:find('%sstate="frozen') then shape.columns_in_sight, shape.frozen_row_count = tonumber(pane:match('%sxSplit="(%d+)') or "") or 0, tonumber(pane:match('%sySplit="(%d+)') or "") or 0 end
	return shape
end
local function extras_of(held)
	--: is(held, Held)
	--: returns(tables.TableLayoutDetails)
	local extras = { merged = {}, omitted_content_labels = {} } --: is(extras, tables.TableLayoutDetails)
	for one in held.after:gmatch('<mergeCell%s+ref="([%u%d:]+)"') do
		if type(one) == "string" then
			local from_column, from_row, to_column, to_row = one:match("^(%u+)(%d+):(%u+)(%d+)$")
			if from_column and to_column then extras.merged[#extras.merged + 1] = { from_number = tonumber(from_row or "") or 1, to_number = tonumber(to_row or "") or 1, from_column = column_of(from_column), to_column = column_of(to_column) } end
		end
	end
	for _, one in ipairs(LEFT_OUT) do if held.after:find("<" .. (one[1] or "") .. "[%s/>]") then extras.omitted_content_labels[#extras.omitted_content_labels + 1] = one[2] or "" end end
	return extras
end

-- Whether the first row has names: a text in each column, none twice, and something else than texts below them, or another look.
local function has_names_at_first(rows, count)
	--: is(rows, List(tables.Row)); is(count, Number)
	--: returns(Boolean)
	local first, is_there, are_others = rows[1], {}, false
	--: is(is_there, Set(String))
	if not first or #rows < 2 or #first.values < count or count == 0 then return false end
	for i, value in ipairs(first.values) do
		if type(value) ~= "string" or value == "" or is_there[value] then return false end
		is_there[value] = true
		for k = 2, #rows do
			local row = rows[k]
			local other = row and row.values[i]
			local kind = other ~= nil and tables.get_value_type(other) or "nothing"
			are_others = are_others or kind ~= "nothing" and kind ~= "text"
		end
	end
	local second = rows[2]
	local top, below = first.cell_styles and first.cell_styles[1], second and second.cell_styles and second.cell_styles[1]
	return are_others or top ~= nil and (top.is_bold == true and not (below and below.is_bold) or top.fill ~= nil and not (below and below.fill == top.fill))
end

local function table_of(tools, book, sheet, held, first_rows, has_names)
	--: is(tools, results.EventLoop); is(book, Book); is(sheet, Sheet); is(held, Held); is(first_rows, List(tables.Row)); is(has_names, Optional(Boolean))
	--: returns(tables.Table)
	-- What the file says of its size is only a hint, but all that's known without reading every row.
	local count, names, heading = column_of(held.before:match('<dimension%s+ref="[^":]*:?(%u*)%d*"') or ""), {}, first_rows[1]
	--: is(names, List(String))
	local seen = 0
	for _, row in ipairs(first_rows) do seen = math.max(seen, #row.values) end
	if held.is_whole and held.count <= #first_rows then count = seen end
	count = math.min(16384, math.max(count, seen))
	local are_names = has_names == nil and has_names_at_first(first_rows, seen) or has_names == true
	for i = 1, count do
		local value = are_names and heading and heading.values[i] or nil
		names[i] = value ~= nil and tables.text(value) or ""
	end
	local columns, skipped = tables.columns(names, true), are_names and 1 or 0
	local ways = walked.new({ event_loop = tools, columns = columns, blocks = { size = BLOCK, read = function(i, told)
		--: is(i, Number); is(told, results.ResultCallback(Optional(List(tables.Row))))
		return read_between(tools, book, held, (i - 1) * BLOCK + 1 + skipped, i * BLOCK + skipped, told)
	end, count = walked.create_row_count_function_of_file(tools, held, skipped), guess = function()
		if held.is_whole then return math.max(0, held.count - skipped), true end
		local said_so = tonumber(held.before:match('<dimension%s+ref="[^":]*:?%u*(%d+)"') or "") or 0
		return math.max(held.count, said_so) - skipped, false
	end, find_row_index = function(key)
		local number = tonumber(key)
		return number and number - skipped or nil
	end } })
	local result = { name = sheet.name, columns = columns, kinds = KINDS, adds = "at the end", removes = false, are_keys_places = true, read_rows = ways.read_rows, count_rows = ways.count_rows, read_shape = function(told)
		--: is(told, results.ResultCallback(tables.Shape))
		return results.deliver_later(tools, told, results.success(shape_of(held)))
	end, read_extras = function(told)
		--: is(told, results.ResultCallback(tables.TableLayoutDetails))
		tools.schedule(function()
			held.ensure(function() return false end, function()
				local trouble = held.trouble
				if trouble then return told(trouble) end
				told(results.success(extras_of(held)))
			end)
		end, tools.now_ms())
		return results.create_operation_sequence().operation
	end, is_first_row_names = are_names, first_row_as_names = function(want_names, told)
		--: is(told, results.ResultCallback(tables.Table))
		return results.deliver_later(tools, told, results.success(table_of(tools, book, sheet, held, first_rows, want_names)))
	end, read_column_as = nil } --: is(result, tables.Table)
	return result
end

-- look: the number of the cell's look, "" for none
local function cell_written(book, column, number, look, value)
	--: is(book, Book); is(column, Number); is(number, Number); is(look, String); is(value, Value)
	--: returns(Optional(String), Optional(String))
	local start = '<c r="' .. tables.letters(column) .. number .. '"' .. (look ~= "" and ' s="' .. look .. '"' or "")
	if type(value) == "string" then return start .. ' t="inlineStr"><is><t xml:space="preserve">' .. tags.escape_text((value:gsub("_(x%x%x%x%x_)", "_x005F_%1"):gsub("[%z\1-\8\11-\31]", function(sign) return ("_x%04X_"):format(sign:byte() or 0) end))) .. "</t></is></c>", nil
	elseif type(value) == "number" then return start .. "><v>" .. ("%.17g"):format(value) .. "</v></c>", nil
	elseif type(value) == "boolean" then return start .. ' t="b"><v>' .. (value and 1 or 0) .. "</v></c>", nil
	elseif value.discriminator == "nothing" then return start .. "/>", nil
	elseif value.discriminator == "formula" then
		if value.source == "shared formula" then return nil, "this cell shares another cell's formula" end
		return start .. "><f>" .. tags.escape_text(value.source) .. "</f></c>", nil
	elseif value.discriminator == "moment" then
		local serial = serial_of(value.text, book.starts_1904)
		if not serial then return nil, "Excel can't store this date" end
		if not is_for_moments(book, tonumber(look) or 0) then
			local found = nil
			--: is(found, Optional(Number))
			for i in pairs(book.looks) do if is_for_moments(book, i) and (not found or i < found) then found = i end end
			if not found then
				-- Formats that every spreadsheet program knows: the short date of the reader's country, and the same with the time.
				local format = value.text:find("T00:00:00$") and 14 or 22
				found = book.new_looks[format]
				if not found then
					local styles = book.parts[book.styles]
					if styles and not styles:find("</[%w_]*:?cellXfs>") then return nil, "this file has no date format: the date would show as a number" end
					-- The first look is that of all cells without one.
					found = 1
					for i in pairs(book.looks) do found = math.max(found, i + 1) end
					for _, i in pairs(book.new_looks) do found = math.max(found, i + 1) end
					book.new_looks[format] = found
				end
			end
			return '<c r="' .. tables.letters(column) .. number .. '" s="' .. ("%d"):format(found) .. '"><v>' .. ("%.17g"):format(serial) .. "</v></c>", nil
		end
		return start .. "><v>" .. ("%.17g"):format(serial) .. "</v></c>", nil
	else return nil, "a cell can't hold this" end
end

-- What a workbook without looks gets. The first two fills have to be these.
local NO_LOOKS = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts><fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills><borders count="1"><border/></borders>'
	.. '<cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs><cellXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/></cellXfs></styleSheet>'

-- The part with the looks, with the new ones.
local function styles_with(book)
	--: is(book, Book)
	--: returns(String)
	local formats, count = {}, 0 --: is(formats, List(Number))
	for format in pairs(book.new_looks) do formats[#formats + 1] = format end
	table.sort(formats, function(a, b) return (book.new_looks[a] or 0) < (book.new_looks[b] or 0) end)
	for _, i in pairs(book.new_looks) do count = math.max(count, i + 1) end
	return ((book.parts[book.styles] or NO_LOOKS):gsub("(<[%w_]*:?cellXfs%s[^>]-count=\")%d+", "%1" .. ("%d"):format(count), 1):gsub("</([%w_]*:?)cellXfs>", function(prefix)
		local new = {} --: is(new, List(String))
		for i, format in ipairs(formats) do new[i] = ('<%sxf numFmtId="%d" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/>'):format(prefix, format) end
		return table.concat(new) .. "</" .. prefix .. "cellXfs>"
	end, 1))
end

local function add_looks(book, texts, steps, fail, next_)
	--: is(book, Book); is(texts, Map(String, String)); is(steps, results.OperationSequence); is(fail, Function({ results.ErrorResult }, {})); is(next_, Function({}, {}))
	--: returns()
	if not next(book.new_looks) then return next_() end
	if book.parts[book.styles] then
		texts[book.styles] = styles_with(book)
		return next_()
	end
	-- A new part has to be named in two others.
	local folder, main = (book.parts.main or ""):match("^(.-)([^/]*)$")
	local links, path, types = (folder or "") .. "_rels/" .. (main or "") .. ".rels", (folder or "") .. "styles.xml", "[Content_Types].xml"
	steps.set_current_operation(book.archive.read(types, function(read)
		if read.discriminator ~= "done" then return fail(read) end
		local own, linked = book.parts[links] or "", 0
		texts[types] = read.value:gsub("</([%w_]*:?)Types>", '<%1Override PartName="/' .. path .. '" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/></%1Types>', 1)
		texts[links], linked = own:gsub("</([%w_]*:?)Relationships>", '<%1Relationship Id="looks" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/></%1Relationships>', 1)
		if linked == 0 or book.archive.file_by_path[path] then return fail(results.failed("this file has no date format: the date would show as a number")) end
		texts[path] = styles_with(book)
		next_()
	end))
end

-- Takes away the results of all formulas, and lets the next program calculate them. gone: cells that are no formula any more, as "B2", by the number of their sheet
local function forget_results(book, texts, gone, steps, fail, next_)
	--: is(book, Book); is(texts, Map(String, String)); is(gone, Map(Number, Set(String))); is(steps, results.OperationSequence); is(fail, Function({ results.ErrorResult }, {})); is(next_, Function({}, {}))
	--: returns()
	local has_formula = false
	local function finish()
		--: returns()
		if not has_formula and not next(gone) then return next_() end
		local path = book.parts.main or ""
		local text = book.parts[path] or ""
		local tag = text:match("<[%w_]*:?calcPr[^>]*>")
		if not tag then text = text:gsub("(</[%w_]*:?sheets>)", '%1<calcPr fullCalcOnLoad="1"/>', 1)
		elseif not tag:find("fullCalcOnLoad", 1, true) then text = text:gsub("(<[%w_]*:?calcPr)", '%1 fullCalcOnLoad="1"', 1) end
		texts[path] = text
		-- The order in which Excel calculated: a cell in it without a formula is an error to it.
		local chain = (path:match("^(.*/)") or "") .. "calcChain.xml"
		if not next(gone) or not book.archive.file_by_path[chain] then return next_() end
		steps.set_current_operation(book.archive.read(chain, function(read)
			if read.discriminator ~= "done" then return fail(read) end
			local sheet = nil
			--: is(sheet, Optional(String))
			-- Those without a number of the sheet have that of the one before.
			texts[chain] = read.value:gsub("<c%s[^>]*>", function(one)
				sheet = one:match('%si="(%d+)"') or sheet
				local of_sheet = gone[tonumber(sheet or "") or 0]
				local is_gone = of_sheet and of_sheet[one:match('%sr="(%u+%d+)"') or ""]
				return is_gone and "" or one
			end)
			next_()
		end))
	end
	local function go(i)
		--: is(i, Number)
		--: returns()
		local sheet = book.sheets[i]
		if not sheet then return finish() end
		local function strip(text)
			--: is(text, String)
			--: returns()
			-- A result stands right after its formula.
			local new = text:gsub("(</[%w_]*:?f>%s*)<[%w_]*:?v>[^<]*</[%w_]*:?v>", "%1"):gsub("(<[%w_]*:?f%s[^>]*/>%s*)<[%w_]*:?v>[^<]*</[%w_]*:?v>", "%1")
			has_formula = has_formula or text:find("<[%w_]*:?f[%s/>]") ~= nil
			if new ~= text then texts[sheet.path] = new end
			go(i + 1)
		end
		local known = texts[sheet.path]
		if known then return strip(known) end
		steps.set_current_operation(book.archive.read(sheet.path, function(read)
			if read.discriminator ~= "done" then return fail(read) end
			strip(read.value)
		end))
	end
	go(1)
end

-- What is to be done with a row, by its number.
--: Work = { was = List(tables.CellChange), new = Map(Number, Value) }
local OLD = "a row has changed since it was loaded"

-- The text of a sheet with these changes. next_(text, cells that are no formula any more, as "B2", the numbers of the new rows)
local function change_sheet(tools, steps, book, sheet, text, changes, fail, next_)
	--: is(tools, results.EventLoop); is(steps, results.OperationSequence); is(book, Book); is(sheet, Sheet); is(text, String); is(changes, tables.TableChanges); is(fail, Function({ results.ErrorResult }, {})); is(next_, Function({ String, Set(String), List(String) }, {}))
	--: returns()
	if #changes.removed > 0 then return fail(results.failed("rows of a sheet can't be deleted here")) end
	-- With another name for its elements, what is written here would be something else.
	local work, wanted, gone, added = {}, {}, {}, {}
	--: is(work, Map(Number, Work)); is(wanted, List(Number)); is(gone, Set(String)); is(added, List(String))
	local function of(number)
		--: is(number, Number)
		--: returns(Work)
		local own = work[number]
		if own then return own end
		local new = { was = {}, new = {} } --: is(new, Work)
		work[number], wanted[#wanted + 1] = new, number
		return new
	end
	for _, row in ipairs(changes.changed) do
		local own = of(tonumber(row.key) or 0)
		for _, cell in ipairs(row.cells) do
			own.was[#own.was + 1] = cell
			if tables.is_same_value(cell.value, cell.was) then continue end
			own.new[cell.column] = cell.value
			local problem = tables.problem_of(sheet.name, KINDS, { cell.value })
			if problem then return fail(results.failed(problem)) end
		end
	end
	for _, row in ipairs(changes.added) do
		local problem = row.before and "a row can only be added at the end of a sheet" or tables.problem_of(sheet.name, KINDS, row.values)
		if problem then return fail(results.failed(problem)) end
	end
	text = text:gsub("<sheetData%s*/>", "<sheetData></sheetData>")
	local seen = without_comments(text)
	if not seen then return fail(results.failed("the sheet " .. sheet.name .. " is written in a way that can't be changed here")) end
	local _, tag_to = seen:find("<sheetData%s*>")
	if not tag_to then return fail(results.failed("there is no place for rows in " .. sheet.name)) end
	local rows_from = tag_to + 1
	local rows_end = seen:find("</sheetData%s*>", tag_to) or #text + 1

	local out, copied, at, last, last_filled, problem = {}, 1, rows_from, 0, 0, nil
	--: is(out, List(String)); is(problem, Optional(String))
	local function written(number, column, look, value)
		--: is(number, Number); is(column, Number); is(look, String); is(value, Value)
		--: returns(String)
		local cell, why = cell_written(book, column, number, look, value)
		if not cell then problem = problem or why end
		return cell or ""
	end
	-- Cells have to be in the order of their columns.
	local function columns_in(own)
		--: is(own, Work)
		--: returns(List(Number))
		local columns = {}
		--: is(columns, List(Number))
		for column in pairs(own.new) do columns[#columns + 1] = column end
		table.sort(columns)
		return columns
	end
	local function put_new(number, own)
		--: is(number, Number); is(own, Work)
		--: returns()
		for _, cell in ipairs(own.was) do if tables.get_value_type(cell.was) ~= "nothing" then problem = problem or OLD end end
		out[#out + 1] = ('<row r="%d">'):format(number)
		for _, column in ipairs(columns_in(own)) do
			local value = own.new[column]
			if value ~= nil and tables.get_value_type(value) ~= "nothing" then out[#out + 1] = written(number, column, "", value) end
		end
		out[#out + 1] = "</row>"
	end
	local function put(line, own)
		--: is(line, Line); is(own, Work)
		--: returns()
		local cells, by_column, columns, next_column = cells_of(book, seen, line), {}, columns_in(own), 1
		--: is(by_column, Map(Number, Cell))
		for _, one in ipairs(cells) do by_column[one.column] = one end
		for _, cell in ipairs(own.was) do
			local now = by_column[cell.column]
			if not tables.is_same_value(now and now.value, cell.was) then problem = problem or OLD end
		end
		local tag = text:sub(line.from, line.inner - 1)
		out[#out + 1] = text:sub(copied, line.from - 1)
		-- Which columns a row has is only a hint, but a wrong one is worse than none.
		out[#out + 1] = tag:gsub('%sspans="[^"]*"', ""):gsub("%s*/>$", ">")
		local from = line.inner
		local function put_before(limit)
			--: is(limit, Number)
			--: returns()
			while (columns[next_column] or limit) < limit do
				local column = columns[next_column] or 0
				local value = own.new[column]
				if value ~= nil and tables.get_value_type(value) ~= "nothing" then out[#out + 1] = written(line.number, column, "", value) end
				next_column = next_column + 1
			end
		end
		for _, cell in ipairs(cells) do
			if cell.column >= (columns[next_column] or math.huge) then
				out[#out + 1] = text:sub(from, cell.from - 1)
				from = cell.from
				put_before(cell.column)
				local value = own.new[cell.column]
				if value ~= nil and columns[next_column] == cell.column then
					local name = tables.letters(cell.column) .. ("%d"):format(line.number)
					if cell.is_shared then problem = problem or "other cells share the formula of " .. name .. ", too" end
					if tables.get_value_type(cell.value) == "formula" and tables.get_value_type(value) ~= "formula" then gone[name] = true end
					out[#out + 1] = written(line.number, cell.column, cell.look > 0 and ("%d"):format(cell.look) or "", value)
					from, next_column = cell.to + 1, next_column + 1
				end
			end
		end
		if next_column <= #columns then
			-- Something else can stand behind the last cell.
			local final = cells[#cells]
			local behind = math.max(from, final and final.to + 1 or line.inner)
			out[#out + 1] = text:sub(from, behind - 1)
			from = behind
			put_before(math.huge)
		end
		out[#out + 1] = line.is_single and "</row>" or text:sub(from, line.to)
		copied = line.to + 1
	end

	-- Goes through all rows: once for how many there are, if some are to come behind them, and once to write.
	local function go_through(each, done)
		--: is(each, Function({ Line }, {})); is(done, Function({}, {}))
		--: returns()
		at, last = rows_from, 0
		walked.in_slices(tools, steps, function(i)
			for _ = 1, 200 do
				local line = next_line(seen, at, last)
				if not line or line.from > rows_end then return nil end
				at, last = line.to + 1, line.number
				each(line)
			end
			return i + 1
		end, function()
			if steps.is_canceled() then return fail({ discriminator = "stopped" }) end
			done()
		end)
	end
	local function write()
		--: returns()
		for i, row in ipairs(changes.added) do
			local number = last_filled + i
			local own = of(number)
			added[i] = ("%d"):format(number)
			for column, value in ipairs(row.values) do if tables.get_value_type(value) ~= "nothing" then own.new[column] = value end end
		end
		table.sort(wanted)
		if (wanted[1] or 1) < 1 or (wanted[#wanted] or 1) > MOST_ROWS then return fail(results.failed("a sheet can't have more rows")) end
		local next_wanted = 1
		local function put_up_to(limit, before)
			--: is(limit, Number); is(before, Number)
			--: returns()
			while (wanted[next_wanted] or limit) < limit do
				local number = wanted[next_wanted] or 0
				local own = work[number]
				out[#out + 1] = text:sub(copied, before - 1)
				copied = before
				if own then put_new(number, own) end
				next_wanted = next_wanted + 1
			end
		end
		go_through(function(line)
			if (wanted[next_wanted] or math.huge) > line.number then return end
			put_up_to(line.number, line.from)
			local own = work[line.number]
			if own then
				put(line, own)
				next_wanted = next_wanted + 1
			end
		end, function()
			put_up_to(math.huge, rows_end)
			local why = problem
			if why then return fail(results.failed(why)) end
			out[#out + 1] = text:sub(copied)
			next_(table.concat(out), gone, added)
		end)
	end
	if #changes.added == 0 then return write() end
	local next_cell = 0
	go_through(function(line)
		if next_cell < line.from then next_cell = seen:find("</c>", line.from, true) or math.huge end
		if next_cell < line.to then last_filled = line.number end
	end, write)
end

function M.tables(options)
	--: is(options, Options)
	--: returns(tables.Tables)
	local tools = options.dependencies
	local function sheet_of(book, name)
		--: is(book, Book); is(name, String)
		--: returns(Optional(Sheet))
		for _, one in ipairs(book.sheets) do if one.name == name then return one end end
		return nil
	end
	-- The same for all tables that are opened after it was listed, so that each needn't open the file again. As it was then.
	local known = nil
	--: is(known, Optional(Book))
	local function book_of(steps, fail, next_)
		--: is(steps, results.OperationSequence); is(fail, Function({ results.ErrorResult }, {})); is(next_, Function({ Book }, {}))
		--: returns()
		local own = known
		if own then return next_(own) end
		open(options, steps, fail, function(book)
			known = book
			next_(book)
		end)
	end

	return { list = function(told)
		--: is(told, results.ResultCallback(tables.Listing))
		local steps = results.create_operation_sequence()
		known = nil
		book_of(steps, told, function(book)
			local listing = { tables = {}, active_table_name = book.at_first } --: is(listing, tables.Listing)
			for i, one in ipairs(book.sheets) do listing.tables[i] = { name = one.name, is_hidden = one.is_hidden } end
			told(results.success(listing))
		end)
		return steps.operation
	end, open = function(name, told)
		--: is(name, String); is(told, results.ResultCallback(tables.Table))
		local steps = results.create_operation_sequence()
		tools.schedule(function()
			book_of(steps, told, function(book)
				local sheet = sheet_of(book, name)
				local file = sheet and book.archive.file_by_path[sheet.path]
				if not sheet or not file then return told(results.failed("there is no table " .. name)) end
				local held = hold(tools, file)
				steps.set_current_operation(read_between(tools, book, held, 1, GUESSED_BY, function(rows)
					if rows.discriminator ~= "done" then return told(rows) end
					told(results.success(table_of(tools, book, sheet, held, rows.value or {}, options.has_names)))
				end))
			end)
		end, tools.now_ms())
		return steps.operation
	end, change = function(all, told)
		--: is(all, List(tables.TableChanges)); is(told, results.ResultCallback(List(tables.Called)))
		local steps = results.create_operation_sequence()
		open(options, steps, told, function(book)
			local replace = book.file.replace
			if not replace then return told(results.failed("this file can't be changed here")) end
			local texts, gone, called, shared = {}, {}, {}, book.shared
			--: is(texts, Map(String, String)); is(gone, Map(Number, Set(String))); is(called, List(tables.Called))
			known = nil
			local function go(i)
				--: is(i, Number)
				--: returns()
				local changes = all[i]
				if not changes then
					return add_looks(book, texts, steps, told, function()
						forget_results(book, texts, gone, steps, told, function()
							steps.set_current_operation(book.archive.write(texts, function(content)
								if content.discriminator ~= "done" then return told(content) end
								steps.set_current_operation(replace(content.value, function(replaced)
									if replaced.discriminator ~= "done" then return told(replaced) end
									told(results.success(called))
								end))
							end))
						end)
					end)
				end
				local sheet = sheet_of(book, changes.table_name)
				if not sheet then return told(results.failed("the table " .. changes.table_name .. " no longer exists")) end
				steps.set_current_operation(book.archive.read(sheet.path, function(read)
					if read.discriminator ~= "done" then return told(read) end
					change_sheet(tools, steps, book, sheet, read.value, changes, told, function(text, no_formulas, added)
						texts[sheet.path], called[i] = text, { added = added, moved = {}, others = {} }
						if next(no_formulas) then gone[sheet.number] = no_formulas end
						go(i + 1)
					end)
				end))
			end
			shared.ensure(function() return false end, function()
				local trouble = shared.trouble
				if trouble then return told(trouble) end
				go(1)
			end)
		end)
		return steps.operation
	end, preview_data_losses = function(all, told)
		--: is(all, List(tables.TableChanges)); is(told, results.ResultCallback(List(results.DataLoss)))
		if #all == 0 then return results.deliver_later(tools, told, results.success({})) end
		local steps, count = results.create_operation_sequence(), 0
		local function ask(is_again)
			--: is(is_again, Boolean)
			--: returns()
			book_of(steps, told, function(book)
				count = 0
				local function go(i)
					--: is(i, Number)
					--: returns()
					local sheet = book.sheets[i]
					if not sheet then
						local losses = {}
						--: is(losses, List(results.DataLoss))
						if count > 0 then losses[1] = { lost_item_description = count == 1 and "the result of the formula" or ("the results of all %d formulas"):format(count), identifying_content = nil, reason = "they may be outdated after an edit. An app that calculates formulas restores them" } end
						return told(results.success(losses))
					end
					steps.set_current_operation(book.archive.read(sheet.path, function(read)
						if read.discriminator ~= "done" then
							-- Somebody has written the file since it was opened.
							known = nil
							if read.discriminator == "stopped" or is_again then return told(read) end
							return ask(true)
						end
						local _, found = read.value:gsub("<[%w_]*:?f[%s/>]", "")
						count = count + found
						go(i + 1)
					end))
				end
				go(1)
			end)
		end
		tools.schedule(function() ask(false) end, tools.now_ms())
		return steps.operation
	end, add_table = nil }
end

return M
