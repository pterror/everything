-- Cells on the clipboard, besides as text (tables.tab_separated_cells): in this program's own format, which keeps the type of each value, and as an HTML table for other programs.
--
--   copied.OWN: the MIME type of the own format. copied.write(rows, cut), copied.read(text) -> rows and cut, or nil if it isn't one. cut: identifies the cut whose cells are moved by pasting this, or nil. rows: a list of rows, each a list of values
--   copied.html(rows): numbers as numbers, and texts marked as such, so that "007" stays a text
--   copied.to_json(value), copied.from_json(json): one value. The result of a formula isn't kept
local json = require("web.json")
local tables = require("tables.table")
local values = require("web.json_validation")
local hash = require("web.hash")

local M = {}

--: local Value = tables.Value
--: local Json = json.Json

M.OWN = "application/x-pdog-cells"

local function to_json(value)
	--: is(value, Value)
	--: returns(Json)
	if type(value) == "string" then return { discriminator = "object", fields = { text = value } }
	elseif type(value) == "number" or type(value) == "boolean" then return value
	elseif value.discriminator == "nothing" then return { discriminator = "null" }
	elseif value.discriminator == "null" then return { discriminator = "object", fields = { null = true } }
	elseif value.discriminator == "nested" then return { discriminator = "object", fields = { nested = value.text } }
	elseif value.discriminator == "bytes" then
		local size = value.size
		return { discriminator = "object", fields = { bytes = hash.hex_from_bytes(value.bytes), size = size or { discriminator = "null" } } }
	elseif value.discriminator == "integer" then return { discriminator = "object", fields = { integer = value.digits } }
	elseif value.discriminator == "moment" then return { discriminator = "object", fields = { moment = value.text } }
	else return { discriminator = "object", fields = { formula = value.source } } end
end

local function from_json(value)
	--: is(value, Optional(Json))
	--: returns(Value)
	if type(value) == "number" or type(value) == "boolean" then return value end
	local all = {} --: is(all, Map(String, Json))
	if type(value) == "table" then if value.discriminator == "object" then all = value.fields else all = {} end end
	local text, bytes, integer, moment, formula, size = all.text, all.bytes, all.integer, all.moment, all.formula, all.size
	local nested = all.nested
	if type(text) == "string" then return text
	elseif all.null == true then return { discriminator = "null" }
	elseif type(nested) == "string" then return { discriminator = "nested", text = nested }
	elseif type(bytes) == "string" then return { discriminator = "bytes", bytes = hash.bytes_from_hex(bytes), size = type(size) == "number" and size or nil }
	elseif type(integer) == "string" then return { discriminator = "integer", digits = integer }
	elseif type(moment) == "string" then return { discriminator = "moment", text = moment }
	elseif type(formula) == "string" then return { discriminator = "formula", source = formula, cached_value = nil } end
	return tables.NOTHING
end

function M.write(rows, cut)
	--: is(rows, List(List(Value))); is(cut, Optional(String))
	--: returns(String)
	local all = {} --: is(all, List(Json))
	for i, row in ipairs(rows) do
		local cells = {} --: is(cells, List(Json))
		for k, value in ipairs(row) do cells[k] = to_json(value) end
		all[i] = { discriminator = "list", items = cells }
	end
	return json.serialize_surrogateescape({ discriminator = "object", fields = { rows = { discriminator = "list", items = all }, cut = cut } })
end

function M.read(text)
	--: is(text, String)
	--: returns(Optional(List(List(Value))), Optional(String))
	local id = nil --: is(id, Optional(String))
	local worked, found = pcall(function()
		local rows, wide, all = {}, nil, values.expect_fields(json.parse_surrogateescape(text))
		--: is(rows, List(List(Value))); is(wide, Optional(Number))
		local cut = all.cut
		if type(cut) == "string" then id = cut end
		for i, row in ipairs(values.expect_items(all.rows)) do
			local cells = {} --: is(cells, List(Value))
			for k, value in ipairs(values.expect_items(row)) do cells[k] = from_json(value) end
			if #cells == 0 or wide and wide ~= #cells then error("not a rectangle", 0) end
			rows[i], wide = cells, #cells
		end
		if #rows == 0 then error("no cells", 0) end
		return rows
	end)
	if not worked then found = nil end
	return found, id
end

local ESCAPED = { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;" } --: is(ESCAPED, Map(String, String))
-- sdval and sdnum are what LibreOffice writes and reads, mso-number-format is what Excel does. "@" is the format for text, 1033 is English (US), whose point the numbers here have.
local TEXT, NUMBER = ' style="mso-number-format:\'\\@\'" sdnum="1033;0;@"', ' sdval="%s" sdnum="1033;"'
function M.html(rows)
	--: is(rows, List(List(Value)))
	--: returns(String)
	local out = { '<meta charset="utf-8"><table>' }
	--: is(out, List(String))
	for _, row in ipairs(rows) do
		out[#out + 1] = "<tr>"
		for _, value in ipairs(row) do
			local kind, text = tables.get_value_type(value), tables.text(value)
			local mark = kind == "text" and text ~= "" and TEXT or kind == "number" and (NUMBER:gsub("%%s", text)) or ""
			out[#out + 1] = "<td" .. mark .. ">" .. text:gsub("[&<>]", ESCAPED):gsub("\r\n?", "\n"):gsub("\n", "<br>") .. "</td>"
		end
		out[#out + 1] = "</tr>"
	end
	out[#out + 1] = "</table>"
	return table.concat(out)
end

M.to_json, M.from_json = to_json, from_json

return M
