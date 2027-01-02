-- Names for files whose content another program gave, without a file of its own.
--
--   naming.of_bytes(name, address, type) -> a name that ends as the type wants it, or nil if nothing says one. name: what the other program calls it; address: where it is from
--   naming.ending(type) -> ".png" and so on, or ""
local percent_encoding = require("web.percent_encoding")
local M = {}

-- The usual one first.
local ENDINGS = { ["image/png"] = { "png" }, ["image/jpeg"] = { "jpg", "jpeg", "jpe", "jfif" }, ["image/gif"] = { "gif" }, ["image/webp"] = { "webp" }, ["image/avif"] = { "avif" }, ["image/bmp"] = { "bmp" }, ["image/svg+xml"] = { "svg" },
	["image/tiff"] = { "tiff", "tif" }, ["image/apng"] = { "png", "apng" }, ["audio/flac"] = { "flac" }, ["audio/ogg"] = { "ogg", "oga", "opus" }, ["audio/mpeg"] = { "mp3" }, ["audio/wav"] = { "wav" }, ["audio/x-wav"] = { "wav" } }
--: is(ENDINGS, Map(String, List(String)))
-- Most file systems allow 255 bytes. What follows is for a number that makes it unique, and the ending.
local LONGEST = 200

function M.file_extension_from_media_type(type_)
	--: is(type_, Optional(String))
	--: returns(String)
	local known = ENDINGS[type_ or ""]
	return known and "." .. (known[1] or "") or ""
end

-- As one name of a file: no folders, nothing invisible, not hidden.
local function clean(name)
	--: is(name, String)
	--: returns(String)
	name = name:gsub("[%z\1-\31\127]", " "):gsub('[/\\:*?"<>|]', "-"):gsub("%s+", " "):gsub("^[%s.]+", ""):gsub("[%s.]+$", "")
	if #name > LONGEST then
		name = name:sub(1, LONGEST)
		-- Not in the middle of a character of UTF-8.
		name = name:gsub("[\192-\255][\128-\191]*$", "")
	end
	return name
end

local function decoded(text)
	--: is(text, String)
	--: returns(String)
	return (percent_encoding.decode(text))
end

function M.of_bytes(name, address, type_)
	--: is(name, Optional(String)); is(address, Optional(String)); is(type_, Optional(String))
	--: returns(Optional(String))
	local out = name and clean(name:match("([^/\\]+)[/\\]*$") or "") or ""
	if out == "" and address then
		local path = address:gsub("[?#].*$", ""):match("^%a[%w+.-]*://[^/]+/(.*)$") or ""
		out = clean(decoded(path:match("([^/]+)/*$") or ""))
	end
	if out == "" then return nil end
	local known = ENDINGS[type_ or ""]
	if not known then return out end
	local own, ending = out:match("^(.+)%.(%w+)$")
	for _, one in ipairs(known) do if ending and ending:lower() == one then return out end end
	-- A browser gives a JPEG as PNG, too, and the name is still that of the JPEG.
	local is_other = false
	for _, all in pairs(ENDINGS) do for _, one in ipairs(all) do if ending and ending:lower() == one then is_other = true end end end
	return (is_other and own or out) .. M.file_extension_from_media_type(type_)
end

return M
