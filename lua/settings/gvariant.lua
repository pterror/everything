-- Values as GLib writes them for people (GVariant's text format, "GVariant Text Format" in GLib's documentation).
--
--   gvariant.read(text) -> a settings.setting.Value. What isn't a yes or no, a number, a text or a list of texts is "other", as it's written
--   gvariant.write(value) -> the text. A number is written so that it fits every type of number that can have it
local settings = require("settings.setting")
local utf8 = require("unicode.utf8")

local M = {}

local ESCAPES = { a = "\a", b = "\b", f = "\f", n = "\n", r = "\r", t = "\t", v = "\v" }
--: is(ESCAPES, Map(String, String))

-- The text that begins at `at`, and where it's over; nil if there is none.
local function read_text(text, at)
	--: is(text, String)
	--: is(at, Number)
	--: returns(Optional(String), Number)
	local quote = text:sub(at, at)
	if quote ~= "'" and quote ~= '"' then return nil, at end
	local out = {} --: is(out, List(String))
	at = at + 1
	while at <= #text do
		local one = text:sub(at, at)
		if one == quote then return table.concat(out), at + 1 end
		if one == "\\" then
			local kind = text:sub(at + 1, at + 1)
			local size = kind == "u" and 4 or kind == "U" and 8 or 0
			local code = size > 0 and tonumber(text:sub(at + 2, at + 1 + size), 16) or nil
			out[#out + 1] = code and utf8.encode_code_point(code) or ESCAPES[kind] or kind
			at = at + 2 + (code and size or 0)
		else
			out[#out + 1] = one
			at = at + 1
		end
	end
	return nil, at
end

local function read_texts(text)
	--: is(text, String)
	--: returns(Optional(List(String)))
	local all, at = {}, 2
	--: is(all, List(String))
	if text == "[]" then return all end
	while true do
		local own, after = read_text(text, at)
		if not own then return nil end
		all[#all + 1] = own
		if text:sub(after) == "]" then return all end
		if text:sub(after, after + 1) ~= ", " then return nil end
		at = after + 2
	end
end

function M.read(written)
	--: is(written, String)
	--: returns(settings.Value)
	if written == "true" or written == "false" then return { discriminator = "yes or no", yes = written == "true" } end
	-- "uint32 5"; 0x05 is a byte
	local number = tonumber(written:match("^%l+%d+ (%S+)$") or written:match("^byte (%S+)$") or written)
	if number then return { discriminator = "number", number = number } end
	local own, after = read_text(written, 1)
	if own and after == #written + 1 then return { discriminator = "text", text = own } end
	local list = written:gsub("^@as ", "")
	local texts = list:sub(1, 1) == "[" and (list ~= "[]" or written:sub(1, 3) == "@as") and read_texts(list) or nil
	if texts then return { discriminator = "texts", texts = texts } end
	return { discriminator = "other", written = written }
end

local function quoted(text)
	--: is(text, String)
	--: returns(String)
	return "'" .. text:gsub("[\\']", "\\%0"):gsub("%c", function(one) return ("\\u%04x"):format(one:byte() or 0) end) .. "'"
end

function M.write(value)
	--: is(value, settings.Value)
	--: returns(String)
	if value.discriminator == "yes or no" then return value.yes and "true" or "false"
	elseif value.discriminator == "number" then return ("%.17g"):format(value.number)
	elseif value.discriminator == "text" then return quoted(value.text)
	elseif value.discriminator == "other" then return value.written end
	local all = {} --: is(all, List(String))
	for i, one in ipairs(value.texts) do all[i] = quoted(one) end
	return "[" .. table.concat(all, ", ") .. "]"
end

return M
