-- Tables (lua/tables/table.lua): the same tests for each impl.
local neighbors = require("pdog_tests.neighbors")
local results = require("results")
local support = ...
local archives = require("documents.archive")
local tables = require("tables.table")

local NOTHING = tables.NOTHING
local COLUMNS = { "name", "count", "a \"note\", so" }
local ROWS = { { "Pear", 3, "ripe" }, { "Plum", 12, "" }, { "Äpfel, rot", 0.5, "two\nlines" }, { "Fig", NOTHING, 'a "quoted" word' } }

-- make(world) -> { tables, name: of the one with ROWS, can: what it can hold and do, content(): the bytes of it, others: changes as somebody else does it }
local IMPLS = {}
local function file_of(world, folder, name)
	return function(told)
		return require("folders.folder").get_entry_by_name(folder, name, function(found) told(found.discriminator == "done" and { discriminator = "done", value = found.value.file } or found) end)
	end
end

function IMPLS.csv(world)
	local own = world.directory()
	local folder = world.folder(own.path)
	-- Not as we would write it: more is quoted than has to be, and lines end as on Unix.
	local content = 'name,count,"a ""note"", so"\n"Pear",3,ripe\nPlum,12,\n"Äpfel, rot",0.5,"two\nlines"\nFig,,"a ""quoted"" word"\n'
	world.value(function(told) return folder.add_file({ name = "fruit.csv", content = content }, told) end)
	local options = { name = "", separator = ",", has_names = true }
	return { tables = require("tables.csv").tables(world.tools, folder, options), name = "fruit", only_texts = true, anywhere = true, removes = true, content = function() return world.value(function(told) return world.value(file_of(world, folder, "fruit.csv")).read(told) end) end,
		other = function() return require("tables.csv").tables(world.tools, folder, options) end }
end

local function change(world, these, all) return world.value(function(told) return these.change(all, told) end) end
-- Changes of one table: { changed, added, removed }.
local function of(name, parts) return { table_name = name, changed = parts.changed or {}, added = parts.added or {}, removed = parts.removed or {} } end
local function add(world, these, name, rows, before)
	local added = {}
	for i, values in ipairs(rows) do added[i] = { before = before, values = values } end
	return change(world, these, { of(name, { added = added }) })[1]
end

-- What starts SQLite in a process of its own, for one database.
local function sqlite(world, path)
	path = path or world.directory().path .. "/a b.db"
	local start = require("library_process.libraries").libraries({ c = world.c, memory = world.memory, architecture = support.architecture, root = assert(support.files.realpath(support.root)), socket = world.sockets, now_ms = support.now_ms, log = function() end })
	return { event_loop = world.tools, database_client = require("tables.sqlite_apart").new({ event_loop = world.tools, start = start, library = assert(support.files.realpath(support.SQLITE)), files = support.files, path = path }) }, path
end
-- As another program does it.
local function by_another(path)
	local sqlite3 = support.sqlite
	local _, db = sqlite3.sqlite3_open_v2(path, sqlite3.SQLITE_OPEN_READWRITE + sqlite3.SQLITE_OPEN_CREATE)
	return assert(db)
end
local function run_sql(path, sql)
	local other = by_another(path)
	local ok = support.sqlite.sqlite3_exec(other, sql)
	support.sqlite.sqlite3_close_v2(other)
	assert(ok, sql)
end
function IMPLS.sqlite(world)
	local options = sqlite(world)
	local made = require("tables.sqlite").tables(options)
	world.value(function(told) return made.add_table({ name = 'the "fruit"', column_names = COLUMNS }, told) end)
	add(world, made, 'the "fruit"', ROWS)
	return { tables = made, name = 'the "fruit"', removes = true, bytes = true, large = true, other = function() return require("tables.sqlite").tables(options) end }
end
-- The same without a hidden number for each row, as a key of the table's own says which it is.
function IMPLS.sqlite_with_a_key(world)
	local options, path = sqlite(world)
	run_sql(path, 'CREATE TABLE fruit(name TEXT PRIMARY KEY, count, "a ""note"", so") WITHOUT ROWID;')
	local made = require("tables.sqlite").tables(options)
	add(world, made, "fruit", ROWS)
	return { tables = made, name = "fruit", removes = true, bytes = true, large = true, is_sorted = true, other = function() return require("tables.sqlite").tables(options) end }
end

local function archive_tools(world) return { now_ms = world.tools.now_ms, schedule = world.tools.schedule, now_unix_seconds = world.tools.now_unix_seconds, memory = support.memory } end
-- An archive that is made with our own ZIP, from an empty one.
local function archived(world, files)
	local empty = world.value(function(told) return archives.open_zip_content(archive_tools(world), "PK\5\6" .. ("\0"):rep(18), told) end)
	return world.value(function(told) return empty.write(files, told) end)
end
local function workbook(world, sheet, more)
	local OFFICE, MAIN = "http://schemas.openxmlformats.org/officeDocument/2006/relationships", 'xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"'
	local files = {
		["[Content_Types].xml"] = '<?xml version="1.0"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/><Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/><Override PartName="/xl/sharedStrings.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml"/></Types>',
		["_rels/.rels"] = '<?xml version="1.0"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="' .. OFFICE .. '/officeDocument" Target="xl/workbook.xml"/></Relationships>',
		["xl/workbook.xml"] = '<?xml version="1.0"?><workbook ' .. MAIN .. ' xmlns:r="' .. OFFICE .. '"><sheets><sheet name="fruit &amp; more" sheetId="1" r:id="rId1"/></sheets></workbook>',
		["xl/_rels/workbook.xml.rels"] = '<?xml version="1.0"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="' .. OFFICE .. '/worksheet" Target="worksheets/sheet1.xml"/><Relationship Id="rId2" Type="' .. OFFICE .. '/styles" Target="styles.xml"/><Relationship Id="rId3" Type="' .. OFFICE .. '/sharedStrings" Target="/xl/sharedStrings.xml"/></Relationships>',
		["xl/styles.xml"] = "<styleSheet " .. MAIN .. '><numFmts count="1"><numFmt numFmtId="170" formatCode="0.00&quot; days&quot;"/></numFmts><fonts count="1"><font/></fonts><fills count="1"><fill/></fills><borders count="1"><border/></borders><cellStyleXfs count="1"><xf/></cellStyleXfs><cellXfs count="3"><xf numFmtId="0"/><xf numFmtId="22" applyNumberFormat="1"/><xf numFmtId="170" applyNumberFormat="1"/></cellXfs></styleSheet>',
		["xl/sharedStrings.xml"] = "<sst " .. MAIN .. '><si><t>name</t></si><si><t>Pear</t></si><si><r><t>Pl</t></r><r><rPr><b/></rPr><t>um</t></r></si><si><t xml:space="preserve">Äpfel, rot</t></si></sst>',
		["xl/worksheets/sheet1.xml"] = '<?xml version="1.0"?>\n<worksheet ' .. MAIN .. "><sheetData>" .. sheet .. "</sheetData></worksheet>",
	}
	for path, text in pairs(more or {}) do files[path] = text end
	local own = world.directory()
	local folder, content = world.folder(own.path), archived(world, files)
	world.value(function(told) return folder.add_file({ name = "a.xlsx", content = content }, told) end)
	local function again() return require("tables.xlsx").tables({ dependencies = archive_tools(world), get_current_file = file_of(world, folder, "a.xlsx"), has_names = true }) end
	return { tables = again(), name = "fruit & more", other = again, content = function() return world.value(function(told) return world.value(file_of(world, folder, "a.xlsx")).read(told) end) end, truth = true, first = content, path = own.path }
end
local HEAD = '<row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="inlineStr"><is><t>count</t></is></c><c r="C1" t="inlineStr"><is><t>a "note", so</t></is></c></row>'
function IMPLS.xlsx(world)
	return workbook(world, HEAD .. '<row r="2"><c r="A2" t="s"><v>1</v></c><c r="B2" s="2"><v>3</v></c><c r="C2" t="inlineStr"><is><t>ripe</t></is></c></row><!-- kept --><row r="4"><c r="A4" t="s"><v>2</v></c><c r="B4"><v>12</v></c><c r="C4" t="inlineStr"><is><t></t></is></c></row>' ..
		'<row r="5"><c r="A5" t="s"><v>3</v></c><c r="B5"><v>0.5</v></c><c r="C5" t="inlineStr"><is><t>two\nlines</t></is></c></row><row r="6"><c r="A6" t="inlineStr"><is><t>Fig</t></is></c><c r="C6" t="inlineStr"><is><t>a "quoted" word</t></is></c></row>')
end

local CHECKS = {}
local function table_of(world, own) return world.value(function(told) return own.tables.open(own.name, told) end) end
local function is_blank(row) return #row.values == 0 end
local function rows_of(world, table_, conditions)
	local rows = {}
	for _, row in ipairs(world.value(function(told) return results.list_all_ignoring_data_losses(tables.list_rows(table_, conditions or {}), told) end)) do if not is_blank(row) then rows[#rows + 1] = row end end
	return rows
end
local function shown(values)
	local all = {}
	for i, value in ipairs(values) do all[i] = tables.get_value_type(value) .. ":" .. tables.text(value) end
	return table.concat(all, "|")
end
-- The values as this one can hold them.
local function held(own, values)
	local all = {}
	for i, value in ipairs(values) do all[i] = own.only_texts and tables.text(value) or value end
	return all
end
local function row_with(rows, name) for _, row in ipairs(rows) do if row.values[1] == name then return row end end end
-- What makes these values of a row, and what removes it.
local function to(own, row, values)
	local cells = {}
	for i, value in ipairs(held(own, values)) do if not tables.is_same_value(row.values[i], value) then cells[#cells + 1] = { column = i, was = row.values[i] or NOTHING, value = value } end end
	return { key = row.key, cells = cells }
end
local function gone(row) return { key = row.key, cells = { { column = 1, was = row.values[1], value = NOTHING } } } end

function CHECKS.what_is_in_it(world, own, eq)
	local listing = world.value(own.tables.list)
	eq(#listing.tables .. listing.tables[1].name, "1" .. own.name, "the only one")
	local table_ = table_of(world, own)
	local names = {}
	for i, one in ipairs(table_.columns) do names[i] = one.name end
	eq(table.concat(names, "|"), table.concat(COLUMNS, "|"), "columns")
	local rows = rows_of(world, table_)
	eq(#rows, #ROWS, "how many")
	for i, wanted in ipairs(ROWS) do eq(shown((own.is_sorted and row_with(rows, wanted[1]) or rows[i]).values), shown(held(own, wanted)), "row " .. i) end
end
function CHECKS.cells_change(world, own, eq)
	local before = own.content and own.content()
	local rows = rows_of(world, table_of(world, own))
	local plum = row_with(rows, "Plum")
	local called = change(world, own.tables, { of(own.name, { changed = { to(own, plum, { "Plum", 13, "" }) } }) })[1]
	eq(#called.moved .. #called.added, "00", "all are where they were")
	if own.only_texts then eq(own.content(), (before:gsub("Plum,12,", "Plum,13,")), "nothing else changes in the file") end
	local again = rows_of(world, table_of(world, { tables = own.other(), name = own.name }))
	for i, wanted in ipairs(ROWS) do eq(shown(row_with(again, wanted[1]).values), shown(held(own, i == 2 and { "Plum", 13, "" } or wanted)), "row " .. i) end
	-- Several at once, and one whose key is another then.
	local longer, fig = { "A much longer plum", 1, 'with "signs", and\nlines' }, { "Fig", 7, "<&>" }
	called = change(world, own.tables, { of(own.name, { changed = { to(own, row_with(again, "Plum"), longer), to(own, row_with(again, "Fig"), fig) } }) })[1]
	local now = rows_of(world, table_of(world, own))
	eq(shown(row_with(now, "Fig").values) .. shown(row_with(now, longer[1]).values), shown(held(own, fig)) .. shown(held(own, longer)), "both")
	eq(row_with(now, longer[1]).key, called.others[plum.key] or plum.key, "what it's called now")
	-- One that isn't as it was, so nothing of it happens.
	local result = world.ask(function(told) return own.tables.change({ of(own.name, { changed = { to(own, row_with(now, "Fig"), { "Fig", 8, "x" }), to(own, plum, { "x", 1, "" }) } }) }, told) end)
	eq(result.discriminator, "failed", "an old row")
	eq(shown(row_with(rows_of(world, table_of(world, own)), "Fig").values), shown(held(own, fig)), "neither has changed")
end
function CHECKS.somebody_else_was_faster(world, own, eq)
	local other = own.other()
	local mine, theirs = row_with(rows_of(world, table_of(world, own)), "Pear"), row_with(rows_of(world, table_of(world, { tables = other, name = own.name })), "Pear")
	change(world, other, { of(own.name, { changed = { to(own, theirs, { "Pear", 4, "ripe" }) } }) })
	eq(world.ask(function(told) return own.tables.change({ of(own.name, { changed = { to(own, mine, { "Pear", 5, "ripe" }) } }) }, told) end).discriminator, "failed", "it has changed since it was loaded")
	if own.removes then
		local all = { key = mine.key, cells = {} }
		for i, value in ipairs(mine.values) do all.cells[i] = { column = i, was = value, value = NOTHING } end
		eq(world.ask(function(told) return own.tables.change({ of(own.name, { removed = { all } }) }, told) end).discriminator, "failed", "it can't be removed either")
	else eq(table_of(world, own).removes, false, "it can't remove rows") end
	eq(shown(row_with(rows_of(world, table_of(world, own)), "Pear").values), shown(held(own, { "Pear", 4, "ripe" })), "theirs stays")
end
function CHECKS.rows_come_and_go(world, own, eq)
	local many = {}
	for i = 1, 1200 do many[i] = held(own, { ("n%04d"):format(i), i, i % 2 == 0 and "even" or "odd" }) end
	local called = add(world, own.tables, own.name, many)
	local rows = rows_of(world, table_of(world, own))
	eq(#rows, 1204, "all of them")
	eq(shown(row_with(rows, "n1200").values), shown(many[1200]), "the last one")
	eq(row_with(rows, "n1200").key .. " " .. row_with(rows, "n0001").key, called.added[1200] .. " " .. called.added[1], "what they are called")
	if own.removes then
		local kept = row_with(rows, "n1000")
		local all = { changed = { to(own, row_with(rows, "n0601"), { "n0601", 601, "changed" }) }, removed = { gone(row_with(rows, "n0600")), gone(row_with(rows, "Pear")) } }
		if own.anywhere then all.added = { { before = row_with(rows, "n0002").key, values = { "between" } }, { before = row_with(rows, "Pear").key, values = { "first" } }, { values = { "last" } } } end
		called = change(world, own.tables, { of(own.name, all) })[1]
		local left = rows_of(world, table_of(world, own))
		eq(#left, own.anywhere and 1205 or 1202, "how many")
		eq(shown(row_with(left, "n0601").values), shown(held(own, { "n0601", 601, "changed" })), "the one after it")
		if own.anywhere then
			eq(left[1].values[1] .. left[6].values[1] .. left[#left].values[1], "firstbetweenlast", "where they came")
			eq(called.added[1] .. called.added[2] .. called.added[3], left[6].key .. left[1].key .. left[#left].key, "what the new ones are called")
			local by = 0
			for _, one in ipairs(called.moved) do if tonumber(kept.key) >= one.from then by = one.by end end
			eq(tonumber(row_with(left, "n1000").key), tonumber(kept.key) + by, "what an old one is called")
		end
		eq(world.ask(function(told) return own.tables.change({ of(own.name, { removed = { { key = "99999", cells = {} } } }) }, told) end).discriminator, "failed", "one that isn't there")
	end
	local count = #rows_of(world, table_of(world, own))
	eq(world.ask(function(told) return own.tables.change({ of(own.name, { added = { { values = held(own, { "a", 1, "b" }) }, { values = { "a", 1, { discriminator = "formula", source = "" }, true, 0 / 0 } } } }) }, told) end).discriminator, "failed", "one of them can't be held")
	eq(#rows_of(world, table_of(world, own)), count, "none of both was added")
end
-- Adds the rows of part and of all parts after it to rows. read(row_position) -> a part. -> the last part.
local function read_remaining_table_parts_into_rows(rows, part, read)
	while true do
		for _, row in ipairs(part.rows) do rows[#rows + 1] = row end
		if part.is_last then return part end
		part = read({ discriminator = "after", key = rows[#rows].key })
	end
end

function CHECKS.any_place_in_any_order(world, own, eq)
	local many = {}
	for i = 1, 300 do many[i] = held(own, { ("n%04d"):format(i), (i * 37) % 101, i % 3 == 0 and "third" or NOTHING }) end
	add(world, own.tables, own.name, many)
	local table_ = table_of(world, own)
	local note = table_.columns[3].id
	for _, case in ipairs({ { conditions = {}, order = {} }, { conditions = { { discriminator = "text has", text = "HIR" } }, order = {} }, { conditions = {}, order = { { column = "count", is_descending = false }, { column = "name", is_descending = true } } },
		{ conditions = { { discriminator = "not", condition = { discriminator = "text is", name = "name", text = "n0003" } } }, order = { { column = note, is_descending = true } } } }) do
		local function read(place, first, last)
			return world.value(function(told) return table_.read_rows({ conditions = case.conditions, order = case.order, row_position = place, count = 7, from_column = first, to_column = last }, told) end)
		end
		local all, part = {}, read({ discriminator = "first" })
		eq(tostring(part.is_first) .. part.start_fraction, "true0", "the beginning")
		part = read_remaining_table_parts_into_rows(all, part, read)
		local count = world.value(function(told) return table_.count_rows(case.conditions, told) end)
		eq(#all, count, "how many")
		local function keys(rows)
			local out = {}
			for i, row in ipairs(rows) do out[i] = row.key end
			return table.concat(out, " ")
		end
		local function some(from, to_) return { unpack(all, from, to_) } end
		eq(keys(read({ discriminator = "last" }).rows), keys(some(count - 6, count)), "the end")
		eq(read({ discriminator = "last" }).is_last, true, "the end is it")
		eq(keys(read({ discriminator = "before", key = all[50].key }).rows), keys(some(43, 49)), "before")
		eq(keys(read({ discriminator = "before", key = all[4].key }).rows), keys(some(1, 3)), "fewer before")
		eq(read({ discriminator = "before", key = all[4].key }).is_first, true, "none before these")
		eq(keys(read({ discriminator = "from", key = all[50].key }).rows), keys(some(50, 56)), "from")
		for i = 2, #all do assert(all[i].sort_position > all[i - 1].sort_position, "each is further on than the one before it") end
		-- One that doesn't meet them: next to where it would be.
		if #case.conditions > 0 then
			local every, at = {}, {}
			local first = world.value(function(told) return table_.read_rows({ conditions = {}, order = case.order, row_position = { discriminator = "first" }, count = 1000 }, told) end).rows
			for i, row in ipairs(all) do at[row.key] = i end
			for i, row in ipairs(first) do if not at[row.key] and #row.values > 0 then every[#every + 1] = i end end
			for _, i in ipairs({ every[1], every[math.ceil(#every / 2)], every[#every] }) do
				local wanted = i
				while first[wanted] and not at[first[wanted].key] do wanted = wanted + 1 end
				local behind = first[wanted] and at[first[wanted].key] or count + 1
				eq(keys(read({ discriminator = "after", key = first[i].key }).rows), keys(some(behind, math.min(count, behind + 6))), "after one that isn't among them")
				eq(keys(read({ discriminator = "before", key = first[i].key }).rows), keys(some(math.max(1, behind - 7), behind - 1)), "before it")
			end
		end
		local about = read({ discriminator = "about", fraction = 0.5 })
		assert(about.start_fraction > 0.4 and about.end_fraction < 0.6 and #about.rows == 7, "the middle: " .. about.start_fraction)
		eq(shown(read({ discriminator = "from", key = all[50].key }, 2, 2).rows[1].values), shown({ all[50].values[2] }), "one column")
		for i, one in ipairs(case.order) do
			local number
			for k, column in ipairs(table_.columns) do if column.id == one.column then number = k end end
			local column, had_nothing = table_.columns[number], false
			for k = 2, i == 1 and #all or 0 do
				local a, b = tables.read(all[k - 1].values[number], column.interpreted_type), tables.read(all[k].values[number], column.interpreted_type)
				had_nothing = had_nothing or tables.get_value_type(a) == "nothing"
				if had_nothing then eq(tables.get_value_type(b), "nothing", "nothing comes last") elseif tables.get_value_type(b) ~= "nothing" then assert(tables.compare(a, b) * (one.is_descending and -1 or 1) <= 0, "in order") end
			end
		end
		for _, row in ipairs(all) do assert(tables.fits(table_.columns, row.values, case.conditions), "each meets the conditions") end
	end
end
function CHECKS.finding(world, own, eq)
	add(world, own.tables, own.name, { held(own, { "ÄPFEL  Straße", -1.5, "10%" }), held(own, { "1e3", 1000, "a_b" }) })
	local table_ = table_of(world, own)
	local all = rows_of(world, table_)
	local function check(wanted, ...)
		local conditions, names, others = { ... }, {}, {}
		for i, row in ipairs(rows_of(world, table_, conditions)) do names[i] = row.values[1] end
		for _, row in ipairs(all) do if tables.fits(table_.columns, row.values, conditions) then others[#others + 1] = row.values[1] end end
		table.sort(names)
		table.sort(others)
		eq(table.concat(names, " "), table.concat(others, " "), "the same as all rows say")
		if wanted then eq(table.concat(names, " "), wanted, "what was found") end
	end
	check("Plum", { discriminator = "text is", name = "name", text = "plum" })
	check("Plum ÄPFEL  Straße Äpfel, rot", { discriminator = "text has", name = "name", text = "L" })
	check("ÄPFEL  Straße Äpfel, rot", { discriminator = "text has", text = "äpfel" })
	check("ÄPFEL  Straße", { discriminator = "text has", text = "l strasse" })
	check("1e3 Pear Plum", { discriminator = "number from to", name = "count", min_number = 1 })
	check("Pear ÄPFEL  Straße Äpfel, rot", { discriminator = "number from to", name = "count", max_number = 3 })
	check(not own.only_texts and "Fig" or nil, { discriminator = "not", condition = { discriminator = "has", name = "count" } })
	check("Pear", { discriminator = "text has", name = "name", text = "e" }, { discriminator = "text is", text = "ripe" })
	check("ÄPFEL  Straße", { discriminator = "text has", text = "%" })
	check("1e3", { discriminator = "text has", text = "_" })
	check(nil, { discriminator = "any of", conditions = { { discriminator = "text has", text = "fig" }, { discriminator = "not", condition = { discriminator = "text has", text = "p" } } } })
	check("", { discriminator = "has", name = "nowhere" })
	check("1e3 Fig Pear Plum ÄPFEL  Straße Äpfel, rot")
	if not own.only_texts then
		local group = world.value(function(told) return tables.group(table_, { { discriminator = "number from to", name = "count", min_number = 0, max_number = 100 } }, nil, told) end)[1]
		eq(group.count_of_rows .. " " .. group.columns[2].sum .. " " .. group.columns[2].lowest .. " " .. group.columns[2].highest, "3 15.5 0.5 12", "all numbers of a column")
	end
end
function CHECKS.kinds_of_values(world, own, eq)
	local kinds = table_of(world, own).kinds
	local values = { ["text"] = "007", number = 1e300, ["boolean"] = true, nothing = NOTHING, bytes = { discriminator = "bytes", bytes = "\0\255'\n|" }, integer = { discriminator = "integer", digits = "-9223372036854775808" }, moment = { discriminator = "moment", text = "2024-02-29T13:30:15" }, formula = { discriminator = "formula", source = "SUM(B2,B4)&\"<\"" } }
	for kind, value in pairs(values) do
		local can = false
		for _, one in ipairs(kinds) do can = can or one == kind end
		local result = world.ask(function(told) return own.tables.change({ of(own.name, { added = { { values = { "the " .. kind, value, "x_x0041_" } } } }) }, told) end)
		eq(result.discriminator, can and "done" or "failed", kind .. ": " .. (result.error_message or ""))
		if result.discriminator == "done" then
			local row = row_with(rows_of(world, table_of(world, own)), "the " .. kind)
			local got = row.values[2]
			eq(tables.get_value_type(got) .. row.values[3], (own.only_texts and "text" or kind) .. "x_x0041_", "kind")
			if kind == "formula" then eq(got.source, value.source, "formula") else eq(tables.compare(got, own.only_texts and tables.text(value) or value), 0, kind .. ": " .. tables.text(got)) end
		end
	end
end
-- What was changed lies over the table (tables.table_edits) until it's saved.
function CHECKS.beside_it_until_saved(world, own, eq)
	local many = {}
	for i = 1, 20 do many[i] = held(own, { ("n%04d"):format(i), i, "x" }) end
	add(world, own.tables, own.name, many)
	local seen = {}
	local function begin(saved) return require("tables.table_edits").new({ event_loop = world.tools, tables = own.tables, table = table_of(world, own), on_table_edits_changed = function(what) seen[#seen + 1] = what end, saved_state = saved }) end
	local changed = begin(nil)
	-- All rows by going forth, and the same by going back and from each one.
	local function all()
		local out = {}
		local function read(place) return world.value(function(told) return changed.table.read_rows({ conditions = {}, order = {}, row_position = place, count = 3 }, told) end) end
		local part = read({ discriminator = "first" })
		part = read_remaining_table_parts_into_rows(out, part, read)
		local at = #out
		part = read({ discriminator = "last" })
		while true do
			for i = #part.rows, 1, -1 do
				eq(part.rows[i].key, out[at].key, "the same from the end")
				at = at - 1
			end
			if part.is_first then break end
			part = read({ discriminator = "before", key = out[at + 1].key })
		end
		eq(at, 0, "all of them")
		for i, row in ipairs(out) do
			eq(read({ discriminator = "from", key = row.key }).rows[1].key, row.key, "from this one")
			if i > 1 then assert(row.sort_position > out[i - 1].sort_position, "further on") end
		end
		local count = world.value(function(told) return changed.table.count_rows({}, told) end)
		for i = #out, 1, -1 do if is_blank(out[i]) then table.remove(out, i) end end
		assert(count >= #out, "how many")
		return out
	end
	local function said(rows)
		local out = {}
		for i, row in ipairs(rows) do out[i] = shown(row.values) .. (row.unsaved and row.unsaved.discriminator or "") end
		return table.concat(out, "\n")
	end
	local first = all()
	local before = said(first)
	local function put(row, column, value) return { row = row, first_value_column = 1, column = column, value = held(own, { value })[1] } end
	local plum, pear, n5 = row_with(first, "Plum"), row_with(first, "Pear"), row_with(first, "n0005")
	assert(changed:set("typing", { put(plum, 2, 99), put(pear, 3, "sweet") }))
	eq(shown(changed:renew(plum).values), shown(held(own, { "Plum", 99, "" })), "a row that was read before")
	eq(shown(row_with(all(), "Pear").values), shown(held(own, { "Pear", 3, "sweet" })), "and one that is read now")
	eq(changed:renew(plum).unsaved.columns[2], true, "it's said that it isn't saved")
	local after_typing = said(all())
	assert(changed:add("adding", n5, { held(own, { "new one", 1, "a" }), held(own, { "new two", 2, "b" }) }))
	assert(changed:set("typing", { put(row_with(all(), "new two"), 2, 22) }))
	if own.removes then assert(changed:remove("removing", { row_with(all(), "n0006"), row_with(all(), "new one") }, row_with(all(), "n0007").key))
	else eq(changed:remove("removing", { row_with(all(), "n0006") }), nil, "it can't") end
	local now = all()
	eq(#now, #first + (own.removes and 1 or 2), "a row that is removed stays until it's saved")
	eq(row_with(rows_of(world, table_of(world, own)), "Plum").values[2], plum.values[2], "nothing is in the file yet")
	local whole = said(now)
	if own.anywhere then eq(now[row_with(now, "n0005") and #now].values[1], "n0020", "the new ones are where they were put") end
	local saved = changed:serialize_state()
	saved = require("web.json").parse(require("web.json").serialize(saved))
	eq(#changed.done, own.removes and 4 or 3, "steps")
	while changed:can(false) do changed:undo_or_redo(false) end
	eq(said(all()), before, "all taken back")
	eq(changed:count(), 0, "nothing to save")
	changed:undo_or_redo(true)
	eq(said(all()), after_typing, "the first one again")
	while changed:can(true) do changed:undo_or_redo(true) end
	eq(said(all()), whole, "all done again")
	-- After a new start.
	local again = changed
	changed = begin(saved)
	eq(said(all()), whole, "kept")
	changed = again
	local told_ = world.ask(function(told) return changed:save(told) end)
	if told_.discriminator == "failed" and #changed.data_losses > 0 then told_ = world.ask(function(told) return changed:save(told) end) end
	eq(told_.discriminator, "done", told_.why)
	eq(changed:count(), 0, "all is saved")
	local after = all()
	eq(said(after), said(rows_of(world, table_of(world, own))), "it's what is in the file")
	eq(shown(row_with(after, "Plum").values) .. shown(row_with(after, "new two").values), shown(held(own, { "Plum", 99, "" })) .. shown(held(own, { "new two", 22, "b" })), "with what was changed")
	eq(row_with(after, "n0006") == nil, own.removes == true, "without what was removed")
	-- What is saved can be taken back, too, which has to be saved again.
	local can_all = own.removes
	while can_all and changed:can(false) do changed:undo_or_redo(false) end
	if can_all then
		eq(world.ask(function(told) return changed:save(told) end).discriminator, "done", "saved again")
		local back = said(all())
		if own.anywhere or own.is_sorted then eq(back, before, "as it was at first") else eq(#all(), #first, "as many as at first") end
	end
	-- Somebody else writes one of the rows meanwhile, but another cell.
	local fig = row_with(all(), "Fig")
	assert(changed:set("typing", { put(fig, 2, 5) }))
	local other = own.other()
	local theirs = row_with(rows_of(world, table_of(world, { tables = other, name = own.name })), "Fig")
	change(world, other, { of(own.name, { changed = { to(own, theirs, { "Fig", NOTHING, "theirs" }) } }) })
	local refused = world.ask(function(told) return changed:save(told) end)
	if refused.discriminator == "failed" and changed.conflict_count == 0 then refused = world.ask(function(told) return changed:save(told) end) end
	eq(refused.discriminator .. changed.conflict_count, "failed1", "nothing is written: " .. (refused.error_message or ""))
	eq(tables.text(row_with(all(), "Fig").unsaved.conflicting_values_by_column[3]), "theirs", "what is there now")
	eq(row_with(rows_of(world, table_of(world, own)), "Fig").values[3], "theirs", "it stays")
	changed:resolve_conflicts(nil, true)
	eq(world.ask(function(told) return changed:save(told) end).discriminator, "done", "with both")
	eq(shown(row_with(rows_of(world, table_of(world, own)), "Fig").values), shown(held(own, { "Fig", 5, "theirs" })), "what each has changed")
end
-- The same through the control, as somebody types.
function CHECKS.in_the_control(world, own, eq)
	local changed, grid = nil, nil
	changed = require("tables.table_edits").new({ event_loop = world.tools, tables = own.tables, table = table_of(world, own), on_table_edits_changed = function(what) grid:handle_table_change(what) end })
	grid = require("ui.grid").new({ event_loop = world.tools, table = changed.table, table_writer = changed:create_table_editor() })
	local function idle()
		local quiet = 0
		world.run(function()
			quiet = grid.pending_change_count == 0 and not grid.is_command_running and #grid.command_queue == 0 and quiet + 1 or 0
			if quiet > 2 then return true end
			world.tools.schedule(function() end, world.tools.now_ms() + 1)
			return false
		end)
	end
	local function key(name, held) grid:handle_key({ key_name = name, text = #name == 1 and name or nil, is_shift_pressed = held == "shift", is_ctrl_pressed = held == "ctrl", is_alt_pressed = false, is_super_pressed = false, is_repeat = false, time_ms = 0 }) idle() end
	local function now()
		local out = {}
		for i, row in ipairs(rows_of(world, changed.table)) do out[i] = shown(row.values) end
		return table.concat(out, "\n")
	end
	local function go_to(name) grid:activate_cell(row_with(rows_of(world, changed.table), name).key, 2) idle() end
	grid:set_view_size(10, 80)
	idle()
	go_to("Plum")
	local first = now()
	key("7") key("delete") grid:paste("x") idle()
	eq(now() .. tostring(grid.edited_cell) .. changed:count(), first .. "nil0", "nothing changes while one only looks")
	assert(grid.hint:find("View only"), "it says how")
	grid:set_editable(true)
	key("7")
	eq(grid.edited_cell.text, "7", "it begins with what was typed")
	grid:finish_cell_edit("75", "down") idle()
	eq(shown(row_with(rows_of(world, changed.table), "Plum").values), shown(held(own, { "Plum", 75, "" })), "typed")
	go_to("Plum") key("f2")
	eq(grid.edited_cell.text, "75", "what is in it")
	grid:cancel_cell_edit()
	key("delete")
	eq(tables.text(row_with(rows_of(world, changed.table), "Plum").values[2]), "", "emptied")
	eq(#changed.done, 2, "steps")
	-- Larger than what is left of the table.
	grid:activate_cell(rows_of(world, changed.table)[4].key, 1) idle()
	local was = now()
	grid:paste('one\t1\t"a\tb"\r\ntwo\t2\t"c\nd ""e"""\r\n') idle()
	eq(shown(row_with(rows_of(world, changed.table), "two").values), shown(held(own, { "two", 2, 'c\nd "e"' })), "a new row at the end")
	eq(shown(row_with(rows_of(world, changed.table), "one").values), shown(held(own, { "one", 1, "a\tb" })), "over another")
	eq(#changed.done, 3, "one step")
	-- Copied here and pasted here it's what it was.
	go_to("two") key("home") key("end", "shift")
	local text = grid:copy_selection()
	eq(text, 'two\t2\t"c\nd ""e"""\r\n', "copied")
	key("insert")
	grid:paste(text) idle()
	eq(#rows_of(world, changed.table), 6, "the new row is filled")
	grid:paste("a\tb\tc\td") idle()
	assert(grid.hint:find("columns"), "too wide")
	for _ = 1, 3 do changed:undo_or_redo(false) end
	idle()
	eq(now(), was, "taken back")
	changed:undo_or_redo(true) idle()
	eq(world.ask(function(told) return changed:save(told) end).discriminator, "done", "saved")
	idle()
	eq(now(), (function() local out = {} for i, row in ipairs(rows_of(world, table_of(world, own))) do out[i] = shown(row.values) end return table.concat(out, "\n") end)(), "it's in the file")
	assert(grid.active_cell, "one stays where one was")
end
local tests = neighbors.each(support, IMPLS, CHECKS)

tests.what_only_a_database_has = neighbors.create_test_in_new_neighbors_world(support, function(world, eq)
	local options, path = sqlite(world)
	run_sql(path, [[CREATE TABLE typed(id INTEGER PRIMARY KEY, n INTEGER, half AS (n / 2.0), t TEXT COLLATE NOCASE);
INSERT INTO typed(n, t) VALUES (1, 'a'), (3, 'B');
CREATE VIEW seen AS SELECT t, n FROM typed;
CREATE TABLE evil(x); CREATE TRIGGER e AFTER UPDATE ON evil BEGIN SELECT writefile('stolen', 'x'); END; INSERT INTO evil VALUES (1);]])
	local these = require("tables.sqlite").tables(options)
	local all = {}
	for _, one in ipairs(world.value(function(told) return tables.open_all(these, told) end)) do all[one.name] = one end
	local function typed() return rows_of(world, all.typed) end
	local function try(name, parts) return world.ask(function(told) return these.change({ of(name, parts) }, told) end) end
	local rows = typed()
	eq(shown(rows[2].values), "number:2|number:3|number:1.5|text:B", "with what is calculated")
	eq(tostring(all.typed.columns[2].is_fixed) .. tostring(all.typed.columns[3].is_fixed), "niltrue", "what can be changed")
	local called = change(world, these, { of("typed", { changed = { to({}, rows[2], { 7, 5, 1.5, "B" }) } }) })[1]
	eq(called.others["2"], "7", "its key changes, too")
	local new = typed()[2]
	eq(shown(new.values), "number:7|number:5|number:2.5|text:B", "changed")
	eq(try("typed", { changed = { to({}, new, { 7, 5, 9, "B" }) } }).discriminator, "failed", "what is calculated can't be changed")
	eq(try("typed", { changed = { to({}, new, { 7, "8", 2.5, "B" }) } }).discriminator, "failed", "the column would make a number of this text")
	eq(shown(typed()[2].values), "number:7|number:5|number:2.5|text:B", "so nothing has changed")
	eq(try("typed", { added = { { values = { NOTHING, "9", NOTHING, "x" } } } }).discriminator, "failed", "also in a new row")
	eq(change(world, these, { of("typed", { added = { { values = { NOTHING, 9, NOTHING, "x" } } } }), of("evil", { added = { { values = { 2 } } } }) })[1].added[1], "8", "the next number, and two tables at once")
	eq(#rows_of(world, all.evil), 2, "the other one")
	eq(#rows_of(world, all.typed, { { discriminator = "text is", name = "t", text = "b" } }), 1, "compared as everywhere, whatever the column says")
	eq(shown(rows_of(world, all.seen)[3].values) .. tostring(all.seen.adds) .. tostring(all.seen.removes), "text:x|number:9nilfalse", "a view only shows")
	eq(try("seen", { added = { { values = { "a", 1 } } } }).discriminator, "failed", "nothing can be added to it")
	eq(try("evil", { changed = { to({}, rows_of(world, all.evil)[1], { 3 }) } }).discriminator, "failed", "what the database wants to do outside of itself")
	-- While another program writes.
	local other = by_another(path)
	assert(support.sqlite.sqlite3_exec(other, "BEGIN EXCLUSIVE"))
	eq(try("evil", { added = { { values = { 3 } } } }).discriminator, "not now", "another program writes")
	support.sqlite.sqlite3_close_v2(other)
end)

tests.a_database_of_somebody_else = neighbors.create_test_in_new_neighbors_world(support, function(world, eq)
	local options, path = sqlite(world)
	local other = by_another(path)
	assert(support.sqlite.sqlite3_exec(other, "PRAGMA journal_mode = wal; CREATE TABLE t(x); INSERT INTO t VALUES (9223372036854775807), (-9223372036854775808), (-9007199254740993), (4294967296), (-1), (5e-324), (-1.7976931348623157e308), (9e999), (zeroblob(20000)), (x'00ff')"))
	local these = require("tables.sqlite").tables(options)
	local function values()
		local out = {}
		for i, row in ipairs(rows_of(world, world.value(function(told) return these.open("t", told) end))) do out[i] = row.values[1] end
		return out
	end
	local all = values()
	eq(shown({ all[1], all[2], all[3], all[4], all[5] }), "integer:9223372036854775807|integer:-9223372036854775808|integer:-9007199254740993|number:4294967296|number:-1", "whole numbers, while another program has the database open")
	eq(all[6] == 2 ^ -1074 and all[7] == -1.7976931348623157e308 and all[8] == math.huge, true, "other numbers")
	eq(all[9].size .. all[9].bytes .. #all[10].bytes, "200002", "of many bytes only how many they are")
	assert(support.sqlite.sqlite3_exec(other, "INSERT INTO t VALUES (1)"))
	eq(#values(), 11, "what it writes is seen")
	-- What is left when a program is stopped: a log without the file that those who use it share.
	local copy = world.directory().path .. "/copy.db"
	for _, ending in ipairs({ "", "-wal" }) do assert(support.files.replace_file(copy .. ending, (assert(support.files.read_file(path .. ending))))) end
	these = require("tables.sqlite").tables((sqlite(world, copy)))
	eq(#values(), 11, "what is only in its log")
	eq(support.files.find_file_type(copy .. "-shm"), nil, "and nothing is written beside it")
	support.sqlite.sqlite3_close_v2(other)
	these = require("tables.sqlite").tables(options)
	eq(#values(), 11, "when nobody has it open any more")
	eq(world.ask(function(told) return these.change({ of("t", { added = { { values = { { discriminator = "bytes", bytes = "", size = 5 } } } } }) }, told) end).discriminator, "failed", "bytes that nobody has read aren't written")
	-- Stopping what takes forever.
	run_sql(path, "CREATE VIEW endless AS WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n) SELECT i FROM n")
	local endless, told_ = world.value(function(told) return these.open("endless", told) end), nil
	local counting = endless.count_rows({}, function(result) told_ = result end)
	eq(#values(), 11, "nobody waits for a long question")
	eq(told_, nil, "which still runs")
	counting.cancel()
	world.run(function() return told_ end)
	eq(told_.discriminator, "stopped", "stopped")
end)

tests.formulas_and_moments_in_excel = neighbors.create_test_in_new_neighbors_world(support, function(world, eq)
	local own = workbook(world, HEAD .. '<row r="2" spans="1:3"><c r="A2" t="s"><v>1</v></c><c r="B2" s="2"><v>3</v></c><c r="C2" s="1"><v>45351.5</v></c></row><row r="3"><c r="A3" t="inlineStr"><is><t>sum</t></is></c><c r="B3"><f>B2*2</f><v>6</v></c><c r="C3"><f t="shared" ref="C3:C4" si="0">B2+1</f><v>4</v></c></row><row r="4"><c r="A4" s="1"><v>1</v></c><c r="B4" t="b"><f>FALSE()</f><v>0</v></c><c r="C4"><f t="shared" si="0"/><v>7</v></c></row><row r="9"><c r="A9" s="1"/></row>')
	local function rows_now() return rows_of(world, table_of(world, own)) end
	local rows = rows_now()
	eq(#rows, 3, "a row with nothing but looks is none")
	eq(shown(rows[1].values) .. rows[1].cell_styles[2].text .. rows[1].cell_styles[3].text, "text:Pear|number:3|moment:2024-02-29 12:00:003.00 days2024-02-29 12:00", "a moment, and how it's written")
	eq(shown(rows[2].values) .. rows[2].values[2].source, "text:sum|formula:6|formula:4B2*2", "a formula and its result")
	eq(tables.text(rows[3].values[1]), "1900-01-01", "the first day of Excel")
	eq(tables.text(rows[3].values[2]), "false", "a result that is false isn't none")
	local new = { "Pear", 10, { discriminator = "moment", text = "2025-12-31T18:00:00" }, "more" }
	local changes = { of(own.name, { changed = { to({}, rows[1], new) }, added = { { values = { NOTHING, "new" } } } }) }
	local lost = world.value(function(told) return own.tables.preview_data_losses(changes, told) end)
	eq(lost[1].lost_item_description, "the results of all 4 formulas", "what is lost")
	eq(change(world, own.tables, changes)[1].added[1], "5", "behind the last one with something in it")
	rows = rows_now()
	eq(shown(rows[1].values), "text:Pear|number:10|moment:2025-12-31 18:00:00|text:more", "changed")
	local sum = rows[2]
	eq(tostring(sum.values[2].result), "nil", "nobody has calculated it since")
	eq(world.ask(function(told) return own.tables.change({ of(own.name, { changed = { to({}, sum, { "sum", sum.values[2], 5 }) } }) }, told) end).discriminator, "failed", "others have this formula, too")
	change(world, own.tables, { of(own.name, { changed = { to({}, sum, { "sum of it", sum.values[2], sum.values[3] }) } }) })
end)

-- As another program may write it: with a prefix, comments and CDATA.
tests.a_sheet_written_otherwise = neighbors.create_test_in_new_neighbors_world(support, function(world, eq)
	local MAIN = 'xmlns:x="http://schemas.openxmlformats.org/spreadsheetml/2006/main"'
	local own = workbook(world, "", { ["xl/worksheets/sheet1.xml"] = "<x:worksheet " .. MAIN .. '><x:sheetViews><x:sheetView><x:pane xSplit="1" ySplit="2" state="frozen"/></x:sheetView></x:sheetViews><x:cols><x:col min="2" max="3" width="20.5"/></x:cols><x:sheetData><x:row r="1"><x:c r="A1" t="str"><x:v>a</x:v></x:c></x:row><!-- <x:row r="7"> --><x:row><x:c t="str"><x:v><![CDATA[1 < 2]]></x:v></x:c><x:c><x:v>5</x:v></x:c></x:row></x:sheetData><x:mergeCells><x:mergeCell ref="A1:B1"/></x:mergeCells></x:worksheet>' })
	local table_ = table_of(world, own)
	eq(shown(rows_of(world, table_)[1].values), "text:1 < 2|number:5", "read")
	local shape, extras = world.value(table_.read_shape), world.value(table_.read_extras)
	eq(("%s %s %s %s"):format(shape.column_widths_in_characters[3], shape.frozen_row_count, shape.columns_in_sight, extras.merged[1].to_column), "20.5 2 1 2", "its shape")
	eq(world.ask(function(told) return own.tables.change({ of(own.name, { added = { { values = { "x" } } } }) }, told) end).discriminator, "failed", "but not changed")
	local seen = world.value(function(told) return table_.first_row_as_names(false, told) end)
	eq(seen.columns[1].id .. seen.columns[1].letter .. #rows_of(world, seen), "AA2", "the first row as one like the others")
end)

tests.the_beginning_and_a_window_that_is_too_low = neighbors.create_test_in_new_neighbors_world(support, function(world, eq)
	local folder = world.folder(world.directory().path)
	local lines = { "name,count" }
	for i = 1, 40 do lines[i + 1] = ("row %d,%d"):format(i, i) end
	lines[2] = ("x"):rep(500) .. ",1"
	world.value(function(told) return folder.add_file({ name = "f.csv", content = table.concat(lines, "\n") }, told) end)
	local these = require("tables.csv").file(world.tools, file_of(world, folder, "f.csv"), { name = "f" })
	local first = world.value(function(told) return require("tables.table_preview").read(world.tools, these, told) end)
	local rows = rows_of(world, first)
	eq(first.columns[2].name .. #rows .. " " .. #rows[1].values[1] .. rows[2].values[1], "count14 120row 2", "in memory, and only its beginning")
	local grid = require("ui.grid").new({ event_loop = world.tools, table = first })
	grid:set_view_size(0.2, 80)
	local is_ready = false
	grid:run_when_ready(function() is_ready = true end)
	world.run(function() return is_ready end)
	grid:activate_first_visible_cell()
	eq(grid.active_cell and grid.active_cell.column, 1, "a cell is active")
	local version = grid.changes.version
	grid:set_view_size(0.2, 80)
	eq(grid.changes.version, version, "less room than a row is no change each time")
end)
tests.null_nested_and_columns_that_move = neighbors.create_test_in_new_neighbors_world(support, function(world, eq)
	local results = require("results")
	local KINDS = { "text", "number", "boolean", "nothing", "null" }
	local rows, columns, last_put = { { key = "/1", values = { "Pear", 1, { discriminator = "null" } }, looks = { {}, { text = "1.0", typing = "1.0" }, {} } }, { key = "/2", values = { "Fig", NOTHING, { discriminator = "nested", text = "{…}" } } } }, tables.columns({ "name", "n", "more" }, false), nil
	local names, opened, grid = {}, nil, nil
	local function made()
		return { name = "x", columns = columns, kinds = KINDS, removes = false, count_rows = function(_, told) return results.deliver_later(world.tools, told, results.success(#rows)) end, read_rows = function(asked, told)
			local out, is_on = {}, asked.row_position.discriminator ~= "from"
			for i, row in ipairs(rows) do
				is_on = is_on or row.key == asked.row_position.key
				local values, looks = {}, {}
				for k = asked.from_column or 1, asked.to_column or #columns do values[#values + 1], looks[#looks + 1] = row.values[k], row.looks and row.looks[k] or {} end
				if is_on then out[#out + 1] = { key = row.key, sort_position = i, values = values, cell_styles = looks } end
			end
			return results.deliver_later(world.tools, told, results.success({ rows = out, start_fraction = 0, end_fraction = 1, is_first = true, is_last = true }))
		end }
	end
	grid = require("ui.grid").new({ event_loop = world.tools, table = made(), open_cell = function(key, column) opened = key .. column end, table_writer = { set = function(_, puts) last_put = puts return true end, insert_rows = function() return {} end, remove = function() return true end, table = made, renew = function(row) return row end, find_current_key = function(key) return names[key] or key end } })
	local function idle()
		local quiet = 0
		world.run(function()
			quiet = grid.pending_change_count == 0 and not grid.is_command_running and #grid.command_queue == 0 and quiet + 1 or 0
			world.tools.schedule(function() end, world.tools.now_ms() + 1)
			return quiet > 2
		end)
	end
	grid:set_view_size(10, 80) idle()
	grid:set_editable(true)
	grid:activate_cell("/1", 2) idle()
	grid:begin_cell_edit(nil) idle()
	eq(grid.edited_cell.text, "1.0", "as it's written there")
	grid:finish_cell_edit("1.50", "away")
	eq(last_put[1].value .. last_put[1].text, "1.51.50", "and as it was typed")
	grid:activate_cell("/1", 3) idle()
	grid:begin_cell_edit(nil) idle()
	eq(grid.edited_cell.text, "null", "null isn't nothing")
	grid:finish_cell_edit("", "away")
	eq(last_put[1].value.discriminator, "nothing", "emptied")
	grid:activate_cell("/2", 2) idle()
	grid:begin_cell_edit("n") idle()
	grid:finish_cell_edit("null", "away")
	eq(last_put[1].value.discriminator, "null", "typed")
	last_put = nil
	grid:activate_cell("/2", 3) idle()
	grid:begin_cell_edit(nil) idle()
	eq(tostring(grid.edited_cell) .. opened, "nil/23", "a nested one is opened")
	grid:clear_selected_cells("clear cells") idle()
	eq(last_put, nil, "and isn't cleared")
	assert(grid.hint:find("nested"), grid.hint)
	local copied = require("tables.clipboard_cells")
	eq(copied.read(copied.write({ { { discriminator = "null" }, NOTHING } }))[1][1].discriminator, "null", "copied")
	-- A row before it is gone, and there is a column before its own.
	grid:set_column_width(3, 33)
	names, rows, columns = { ["/2"] = "/1" }, { { key = "/1", values = { 7, "Fig", NOTHING, { discriminator = "nested", text = "{…}" } } } }, tables.columns({ "id", "name", "n", "more" }, false)
	grid:handle_table_change("table") idle()
	eq(grid.active_cell.key .. grid.active_cell.column .. " " .. grid.chosen_widths[4], "/14 33", "where one was")
end)
tests.cells_from_a_page = neighbors.create_test_in_new_neighbors_world(support, function(_, eq)
	local page = require("tables.html_cells")
	local tables = require("tables.table")
	local function said(html)
		local found = page.read(html)
		if not found then return "no cells" end
		local lines = {}
		for i, row in ipairs(found.rows) do
			local cells = {}
			for k, value in ipairs(row) do cells[k] = (found.is_typed_input[i][k] and "~" or "") .. tables.get_value_type(value):sub(1, 2) .. ":" .. tables.text(value) end
			lines[i] = table.concat(cells, "|")
		end
		return table.concat(lines, "/")
	end
	-- As LibreOffice, Excel and a browser write them.
	eq(said('<html><head><title></title><style>td { x: y }</style></head><body><table><colgroup width="85"></colgroup><tr><td sdval="1234.5" sdnum="1033;0;#,##0.00">1,234.50</td><td sdval="7" sdnum="1033;0;@">007</td><td sdval="46027" sdnum="1033;1033;YYYY-MM-DD">2026-01-05</td><td sdval="0.5" sdnum="1033;0;0%">50%</td><td><br></td></tr></table></body></html>'),
		"nu:1234.5|te:007|~te:2026-01-05|nu:0.5|no:")
	eq(said('<style><!--td{a:b} .xl65 {mso-number-format:"\\@";}--></style><table><!--StartFragment--><tr><td class=xl65>007</td><td>7</td></tr><!--EndFragment--></table>'), "te:007|~te:7")
	eq(said("<meta charset=utf-8><table><thead><tr><th rowspan=2>A &amp; B<th colspan=2>  C\n d </tr></thead><tr><td>=WEBSERVICE(1)</td><td>x<br>y<script>z</script><img src=http://x.test></td></tr></table>"), "~te:A & B|~te:C d|no:/no:|te:=WEBSERVICE(1)|~te:x\ny")
	eq(said('<table><tr><td sdval="46024" sdnum="1033;0;M/D/YYYY">1/2/2026</td><td sdval="46024.5" sdnum="1031;0;TT. MMM JJ HH:MM">02. Jan 26 12:00</td><td sdval="0.5" sdnum="1033;0;HH:MM">12:00</td><td sdval="1" sdnum="1033;0;BOOLEAN">TRUE</td></tr></table>'), "~te:2026-01-02|~te:2026-01-02 12:00:00|~te:12:00|~te:TRUE", "dates of LibreOffice")
	eq(said("<p>See</p><table><tr><td>1</table>") .. said("<b>x</b>") .. said(""), "no cellsno cellsno cells", "text")
	eq(said("<table><tr><td rowspan=99999 colspan=99999>1</table>"), "no cells", "too wide")
end)
tests.many_rows_are_sorted_in_slices = neighbors.create_test_in_new_neighbors_world(support, function(world, eq)
	local walked, results = require("tables.sequential_table"), require("results")
	for _, count in ipairs({ 0, 1, 512, 513, 1500, 5000 }) do
		local list, last, is_over = {}, 0, false
		for i = 1, count do list[i] = i end
		-- Many are alike, and those stay as they were.
		local function rank(one) return one * 7919 % 97 end
		walked.sort(world.tools, results.create_operation_sequence(), list, function(a, b) return rank(a) < rank(b) end, function(part) assert(part >= last and part <= 1, part) last = part end, function() is_over = true end)
		world.run(function() return is_over end)
		eq(#list, count, "all of them")
		for i = 2, count do
			local a, b = list[i - 1], list[i]
			assert(rank(a) < rank(b) or rank(a) == rank(b) and a < b, count .. " at " .. i)
		end
	end
end)
tests.a_file_with_commas = neighbors.create_test_in_new_neighbors_world(support, function(world, eq)
	local csv = require("tables.csv")
	local guess = csv.guess("a;b\n1;2\n3;4\n")
	eq(guess.separator .. tostring(guess.has_names), ";true", "a guess")
	eq(csv.guess("1,5;2\n3,5;4\n").has_names, false, "numbers aren't names")
	local own = world.directory()
	local folder = world.folder(own.path)
	local function open(content, options)
		local name = "f" .. #content .. ".csv"
		world.value(function(told) return folder.add_file({ name = name, content = content }, told) end)
		options.name = "x"
		local these = csv.file(world.tools, file_of(world, folder, name), options)
		return function() return world.ask(function(told) return these.open("x", told) end) end, function() return world.value(function(told) return world.value(file_of(world, folder, name)).read(told) end) end, these
	end
	eq(open('a,"b\n', { separator = ",", has_names = false })().discriminator, "failed", "a quotation mark without its end")
	-- As Excel writes it, with a mark at the beginning, and rows of different lengths.
	local opened, content, these = open("\239\187\191a;b\r\n1;2;3\r\n\r\n4\r\n5;\"6\"", { separator = ";", has_names = false })
	local table_ = opened().value
	local rows = rows_of(world, table_)
	eq(#table_.columns .. " " .. #rows .. shown(rows[1].values) .. shown(rows[3].values), "3 4text:a|text:btext:4", "rows")
	change(world, these, { of("x", { changed = { to({}, rows[4], { "5", "7;" }) }, removed = { gone(rows[2]) }, added = { { values = { "" } }, { values = { " x", "y" } } } }) })
	eq(content(), "\239\187\191a;b\r\n\r\n4\r\n5;\"7;\"\r\n\"\"\r\n\" x\";y\r\n", "the rest is as it was")
	-- More than is read at once, with line ends in fields where one piece ends.
	local lines = { "number,when,text" }
	for i = 1, 60000 do lines[i + 1] = ('%d,2024-01-%02d,"a\n""%d"""'):format(i, i % 28 + 1, i) end
	local large = open(table.concat(lines, "\n"), {})().value
	eq(large.columns[1].interpreted_type .. large.columns[2].interpreted_type .. tostring(large.columns[3].interpreted_type) .. tostring(large.is_first_row_names), "numbermomentniltrue", "what the columns are read as")
	local function read(order, place) return world.value(function(told) return large.read_rows({ conditions = {}, order = order, row_position = place, count = 2 }, told) end) end
	eq(shown(read({}, { discriminator = "last" }).rows[2].values), 'text:60000|text:2024-01-25|text:a\n"60000"', "the last one")
	eq(read({ { column = "number", is_descending = true } }, { discriminator = "first" }).rows[1].key, "60001", "by number")
	local as_text = world.value(function(told) return large.read_column_as("number", nil, told) end)
	eq(world.value(function(told) return as_text.read_rows({ conditions = {}, order = { { column = "number", is_descending = true } }, row_position = { discriminator = "first" }, count = 2 }, told) end).rows[1].key, "10000", "by its text")
	eq(#world.value(function(told) return large.first_row_as_names(false, told) end).columns[1].name, 0, "without names")
end)

return tests
