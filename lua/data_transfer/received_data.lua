-- What another program gives, by the clipboard or by dragging, as things of their own: files, bytes of some type, or a text.
--
--   taking.type_of(types) -> the best of them that is any use here, or nil
--   taking.take(given, tools, done): reads it. done(came, why): a list of what came, which is empty if it was nothing, and why, for people. tools:
--     is_there(path) -> whether it's a file or a folder that can be read. later(fn): calls it when nobody waits for an answer any more
--   taking.picture_types(types) -> the types of a picture among them, best first. Firefox offers some that turn out to be empty. taking.name_type(types) -> the type that tells its name, or nil; plain(data) -> the text of that
--   taking.about(types) -> the types of them that only tell what is known about the rest, such as its address
-- Taken for granted: that a program offers its best types first or at least honestly, and that who offers a file next to its bytes means
-- the file, which has a name and all there is to know about it.
local encodings = require("unicode.encodings")
local link_files = require("files.internet_shortcuts")
local selections = require("window.data_exchange")
local percent_encoding = require("web.percent_encoding")

local M = {}

-- One of path, bytes, text and link. type, name: of bytes, as the other program says; type of a text: "text/html" if it's that, otherwise nil. link: an address, of which nothing else came.
-- is_converted: the other program made the bytes from a file that it doesn't give. from: the address of the bytes themselves. title: what the other program calls it.
--: ReceivedItem = { is_converted = Optional(Boolean), path = Optional(String), name = Optional(String), bytes = Optional(String), media_type = Optional(String), text = Optional(String), link = Optional(String), source_url = Optional(String), title = Optional(String) }
--: Done = Function({ List(ReceivedItem), Optional(String) }, {})
--: Tools = { path_exists = Function({ String }, { Boolean }), schedule_timeout = Function({ Function({}, {}) }, {}) }
--: is_data_type(Tools)
-- picture: where the picture that is dragged is from. link: where what is dragged leads to.
--: About = { picture = Optional(String), link = Optional(String), title = Optional(String), name = Optional(String) }

-- What moves is there before what doesn't, and what is exact before what isn't: a program that converts offers many.
local BYTES = { "image/gif", "image/apng", "image/png", "image/webp", "image/avif", "image/jpeg", "image/tiff", "image/bmp", "audio/flac", "audio/ogg", "audio/mpeg",
	"audio/wav", "audio/x-wav" }
-- What Chromium gives of a picture that is dragged, whatever it is, with ;name="hills.png" behind it.
local ANY = "^application/octet%-stream%f[;%z]"
-- GTK's file managers before GTK 4 give the first line only to each other: whether the files are to be copied or moved.
local FILES = { "text/uri-list", "x-special/gnome-copied-files" }
-- Browsers say in these where something is from. Firefox gives the first two only with a picture, in UTF-16 like the third; Chromium has the third in UTF-8, and none of the first two. Read in this order, so that a later one only adds
-- what is missing.
-- Not read: "DELETE", which Firefox also offers. It never answers that, and nothing after it.
local PROMISED, PROMISED_NAME, MOZ_URL, HTML = "application/x-moz-file-promise-url", "application/x-moz-file-promise-dest-filename", "text/x-moz-url", "text/html"
local ABOUT = { PROMISED, PROMISED_NAME, HTML, MOZ_URL }

-- Of all types that fit, in the order in which they are tried.
local function candidates(types)
	--: is(types, Map(String, Boolean))
	--: returns(List(String))
	local out, text = {}, selections.find_text_type(types)
	--: is(out, List(String))
	for _, one in ipairs(FILES) do if types[one] then out[#out + 1] = one end end
	local bytes = {}
	--: is(bytes, List(String))
	-- That is the file as it was, and the others would be made from it.
	for one in pairs(types) do if one:find(ANY) then out[#out + 1] = one end end
	for _, one in ipairs(BYTES) do if types[one] then bytes[#bytes + 1] = one end end
	if #bytes == 0 then
		for one in pairs(types) do if one:find("^image/%w") or one:find("^audio/%w") then bytes[#bytes + 1] = one end end
		table.sort(bytes)
	end
	-- Cells and words of an office program are offered as pictures of them, too; an address beside a picture says where that is from.
	local is_office = text ~= nil and (types["text/rtf"] or types["application/rtf"] or types["text/richtext"]) ~= nil
	if is_office and text then out[#out + 1] = text end
	for _, one in ipairs(bytes) do out[#out + 1] = one end
	if text and not is_office then out[#out + 1] = text end
	if #out == 0 and types[HTML] then out[1] = HTML end
	return out
end

function M.type_of(types)
	--: is(types, Map(String, Boolean))
	--: returns(Optional(String))
	return candidates(types)[1]
end

function M.picture_types(types)
	--: is(types, Map(String, Boolean))
	--: returns(List(String))
	local out = {} --: is(out, List(String))
	for _, one in ipairs(candidates(types)) do if one:find("^image/") or one:find(ANY) then out[#out + 1] = one end end
	return out
end

function M.name_type(types)
	--: is(types, Map(String, Boolean))
	--: returns(Optional(String))
	return types[PROMISED_NAME] and PROMISED_NAME or nil
end

-- The paths in a list of addresses (RFC 2483), and the first other address.
function M.addresses(list)
	--: is(list, String)
	--: returns(List(String), Optional(String))
	local paths, other = {}, nil
	--: is(paths, List(String))
	--: is(other, Optional(String))
	for line in list:gmatch("[^\r\n%z]+") do
		-- file:///x, file://localhost/x and file:/x (RFC 8089). Any other host is another machine's.
		local path = line:match("^file://localhost(/.*)$") or line:match("^file://(/.*)$") or line:match("^file:(/[^/].*)$")
		if path then
			paths[#paths + 1] = (percent_encoding.decode(path))
		elseif line:sub(1, 1) ~= "#" and line:find("^%a[%w+.-]*:") then
			other = other or line
		end
	end
	return paths, other
end

-- Firefox writes UTF-16, without a mark.
local function plain(data)
	--: is(data, String)
	--: returns(String)
	if data:find("%z") then data = encodings.decode_reversibly(data, "utf-16le") end
	return (data:gsub("%z", ""))
end
M.plain = plain

local function is_address(text)
	--: is(text, String)
	--: returns(Boolean)
	return text:find("^%a[%w+.-]*:%S+$") ~= nil and not text:find("^[Dd][Aa][Tt][Aa]:") and not text:find("^[Bb][Ll][Oo][Bb]:") and #text < 8192
end

local NAMED = { amp = "&", lt = "<", gt = ">", quot = '"', apos = "'", nbsp = " " } --: is(NAMED, Map(String, String))
-- An attribute of the first tag with this name.
local function attribute(html, tag, name)
	--: is(html, String); is(tag, String); is(name, String)
	--: returns(Optional(String))
	local inside = html:match("<" .. tag .. "%s([^>]*)>")
	if not inside then return nil end
	inside = " " .. inside
	local found = inside:match("%s" .. name .. '%s*=%s*"([^"]*)"') or inside:match("%s" .. name .. "%s*=%s*'([^']*)'")
	if type(found) ~= "string" then return nil end
	found = found:gsub("&(%a+);", function(one) return NAMED[one] or "&" .. one .. ";" end)
	return (found:gsub("&#(%d+);", function(one)
		local code = tonumber(one) or 0
		return code < 128 and string.char(code) or "&#" .. one .. ";"
	end))
end

-- What data of one of ABOUT adds to what is known.
local function add_about(about, mime, data)
	--: is(about, About)
	--: is(mime, String)
	--: is(data, String)
	--: returns()
	local text = plain(data)
	if mime == PROMISED then
		local address = text:match("^%s*(.-)%s*$") or ""
		if is_address(address) then about.picture = address end
	elseif mime == PROMISED_NAME then
		if text ~= "" then about.name = text end
	elseif mime == MOZ_URL then
		local address, title = text:match("^([^\r\n]*)[\r\n]*([^\r\n]*)")
		if address and is_address(address) and address ~= about.picture then about.link = about.link or address end
		if title and title ~= "" and title ~= address then about.title = about.title or title end
	else
		local source, target, title = attribute(text, "img", "src"), attribute(text, "a", "href"), attribute(text, "img", "alt")
		if source and is_address(source) then about.picture = about.picture or source end
		if target and is_address(target) then about.link = target end
		if title and title ~= "" then about.title = title end
	end
end

function M.list_metadata_types(types)
	--: is(types, Map(String, Boolean))
	--: returns(List(String))
	local out = {} --: is(out, List(String))
	for _, one in ipairs(ABOUT) do if types[one] then out[#out + 1] = one end end
	return out
end

-- Reads what is known about it, but a file has its own name. read(told)
local function read_about(given, tools, told)
	--: is(given, selections.DataOffer)
	--: is(tools, Tools)
	--: is(told, Function({ About }, {}))
	--: returns()
	local about, all = {}, M.list_metadata_types(given.media_types) --: is(about, About)
	local function go_on(i)
		--: is(i, Number)
		--: returns()
		local mime, is_answered = all[i], false
		if not mime then return told(about) end
		local function answer(data)
			--: is(data, Optional(String))
			--: returns()
			if is_answered then return end
			is_answered = true
			if data then add_about(about, mime, data) end
			go_on(i + 1)
		end
		given.read(mime, answer)
		tools.schedule_timeout(function() answer(nil) end)
	end
	go_on(1)
end

function M.read_items(given, tools, done)
	--: is(given, selections.DataOffer)
	--: is(tools, Tools)
	--: is(done, Done)
	--: returns()
	local tried, address, why = candidates(given.media_types), nil, nil
	--: is(address, Optional(String))
	--: is(why, Optional(String))
	local about = {} --: is(about, About)
	local function finish(came)
		--: is(came, List(ReceivedItem))
		--: returns()
		given.finish_reading()
		done(came, why)
	end
	-- Whether a text is only the address that is known already.
	local function is_link(text)
		--: is(text, String)
		--: returns(Boolean)
		local one = text:match("^%s*(%S+)%s*$")
		return one ~= nil and is_address(one) and (one == address or one == about.link or one == about.picture)
	end
	local function go_on(at)
		--: is(at, Number)
		--: returns()
		local mime = tried[at]
		if not mime then
			local link = about.picture or address or about.link
			return finish(link and { { link = link, title = about.title } } or {})
		end
		local is_text = mime == selections.find_text_type(given.media_types)
		local function came_in(data)
			--: is(data, Optional(String))
			--: returns()
			local came = {}
			--: is(came, List(ReceivedItem))
			if not data or data == "" then return go_on(at + 1) end
			if mime == FILES[1] or mime == FILES[2] then
				local paths, other = M.addresses(data)
				address = address or other
				for _, path in ipairs(paths) do
					if tools.path_exists(path) then came[#came + 1] = { path = path } else why = path .. " doesn't exist or can't be read" end
				end
			elseif mime:find("^image/") or mime:find("^audio/") or mime:find(ANY) then
				-- Firefox encodes a picture that is dragged anew, in each type that it offers.
				came[1] = { is_converted = given.media_types[PROMISED] == true and not mime:find(ANY), bytes = data, name = about.name or mime:match(';name="([^"]+)"'), media_type = not mime:find(ANY) and mime or nil, source_url = about.picture, title = about.title }
			elseif mime == HTML then
				-- Without any words it's only a picture, whose address is known.
				local text = plain(data)
				if text:gsub("<[^>]*>", ""):find("%S") then came[1] = { text = text, media_type = HTML } end
			elseif not is_link(data) then
				local link = link_files.find_web_address(data)
				came[1] = link and { link = link, title = about.title } or { text = data }
			end
			if #came > 0 then finish(came) else go_on(at + 1) end
		end
		if is_text then selections.read_text(given, came_in) else given.read(mime, came_in) end
	end
	read_about(given, tools, function(found)
		about = found
		go_on(1)
	end)
end

return M
