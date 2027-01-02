-- Parses, resolves and writes URLs (RFC 3986).
local M = {}

-- scheme, host: In lowercase. port: As given, or the default port of the scheme. path: As written, or "/" if a URL with a host has none.
-- query, fragment: Without "?" and "#". userinfo: What comes before "@", such as a user name and password, so don't show it to people.
--: Url = { scheme = String, userinfo = Optional(String), host = String, port = Optional(Number), path = String, query = Optional(String), fragment = Optional(String) }

local DEFAULT_PORTS = { http = 80, https = 443, ftp = 21 }
--: is(DEFAULT_PORTS, Map(String, Number))

-- RFC 3986, section 5.2.4.
local function remove_dot_segments(path)
	--: is(path, String)
	--: returns(String)
	local segments, ends_with_slash = {}, false
	--: is(segments, List(String))
	for segment in (path .. "/"):gmatch("([^/]*)/") do
		ends_with_slash = segment == "." or segment == ".."
		if segment == ".." then segments[#segments > 1 and #segments or 2] = nil elseif segment ~= "." then segments[#segments + 1] = segment end
	end
	return table.concat(segments, "/") .. (ends_with_slash and "/" or "")
end

local function split_query_and_fragment(text)
	--: is(text, String)
	--: returns(String, Optional(String), Optional(String))
	local before_fragment, fragment = text:match("^([^#]*)#(.*)$")
	local without_fragment = before_fragment or text
	local path, query = without_fragment:match("^([^?]*)%?(.*)$")
	return path or without_fragment, query, fragment
end

local function clean_input(text)
	--: is(text, String)
	--: returns(String)
	-- Browsers do the same: characters that a URL can't contain are percent-encoded.
	return (text:gsub("^%s+", ""):gsub("%s+$", ""):gsub("[\r\n\t]", ""):gsub("[%z\1-\32\"<>\127-\255]", function(character)
		--: is(character, String)
		return ("%%%02X"):format(character:byte() or 0)
	end))
end

-- Returns nil if the text has no scheme, or if the host of an http, https or ftp URL is missing or invalid.
function M.parse_url(text)
	--: is(text, String)
	--: returns(Optional(Url))
	local scheme, after_scheme = clean_input(text):match("^(%a[%w+.-]*):(.*)$")
	if not scheme or not after_scheme then return nil end
	scheme = scheme:lower()
	local before_query, query, fragment = split_query_and_fragment(after_scheme)
	local authority, path = before_query:match("^//([^/]*)(.*)$")
	if not authority or not path then return { scheme = scheme, userinfo = nil, host = "", port = nil, path = before_query, query = query, fragment = fragment } end
	local userinfo, host = authority:match("^(.*)@([^@]*)$")
	host = host or authority
	local name, port = host:match("^(.-):(%d*)$")
	-- The colons in an IPv6 address such as "[::1]" don't separate a port.
	if name and name:find("^%[") and not name:find("%]$") then name, port = nil, nil end
	host = (name or host):lower()
	if DEFAULT_PORTS[scheme] and (host == "" or not (host:find("^[%w%-._~!$&'()*+,;=]+$") or host:find("^%[[%x:.]+%]$"))) then return nil end
	return { scheme = scheme, userinfo = userinfo, host = host, port = tonumber(port or "") or DEFAULT_PORTS[scheme], path = path == "" and "/" or remove_dot_segments(path), query = query, fragment = fragment }
end

function M.serialize_url(url)
	--: is(url, Url)
	--: returns(String)
	local port, userinfo, query, fragment = url.port, url.userinfo, url.query, url.fragment
	return url.scheme .. ":" .. ((url.host ~= "" or url.scheme == "file") and "//" .. (userinfo and userinfo .. "@" or "") .. url.host .. (port and port ~= DEFAULT_PORTS[url.scheme] and (":%d"):format(port) or "") or "")
		.. url.path .. (query and "?" .. query or "") .. (fragment and "#" .. fragment or "")
end

-- Returns the path and query, which an HTTP request begins with, such as "/a?b".
function M.get_request_target(url)
	--: is(url, Url)
	--: returns(String)
	local query = url.query
	return url.path .. (query and "?" .. query or "")
end

-- Resolves a reference in a document at `base`, such as "../a?b" or a whole URL. Returns nil if it's an invalid URL.
function M.resolve_reference(base, reference)
	--: is(base, Url)
	--: is(reference, String)
	--: returns(Optional(Url))
	local absolute_url = M.parse_url(reference)
	if absolute_url then return absolute_url end
	if reference:find("^%s*%a[%w+.-]*:") then return nil end
	local cleaned = clean_input(reference)
	if cleaned:find("^//") then return M.parse_url(base.scheme .. ":" .. cleaned) end
	local path, query, fragment = split_query_and_fragment(cleaned)
	local resolved = { scheme = base.scheme, userinfo = base.userinfo, host = base.host, port = base.port, path = path, query = query, fragment = fragment } --: is(resolved, Url)
	if path == "" then
		resolved.path = base.path
		if not query then resolved.query = base.query end
	elseif path:sub(1, 1) ~= "/" then resolved.path = remove_dot_segments((base.path:match("^(.*/)") or "/") .. path)
	else resolved.path = remove_dot_segments(path) end
	return resolved
end

-- Returns the relative URL that leads from a document at base_url to target_url, such as "../a.html#b": the inverse of resolve_reference. Returns
-- the whole URL if they differ in the scheme, user, host or port, or if the path of one doesn't begin with "/".
function M.create_relative_url(base_url, target_url)
	--: is(base_url, Url); is(target_url, Url)
	--: returns(String)
	local base_path, target_path, query, fragment = base_url.path, target_url.path, target_url.query, target_url.fragment
	if base_url.scheme ~= target_url.scheme or base_url.userinfo ~= target_url.userinfo or base_url.host ~= target_url.host or base_url.port ~= target_url.port or base_path:sub(1, 1) ~= "/" or target_path:sub(1, 1) ~= "/" then return M.serialize_url(target_url) end
	if base_path == target_path and base_url.query == query and fragment then return "#" .. fragment end
	-- The length of the path of the innermost folder that both are in, with its "/".
	local common_folder_length = 1
	while true do
		local separator_position = base_path:find("/", common_folder_length + 1, true)
		if not separator_position or base_path:sub(1, separator_position) ~= target_path:sub(1, separator_position) then break end
		common_folder_length = separator_position
	end
	local _, parent_count = base_path:sub(common_folder_length + 1):gsub("/", "")
	local relative_path = ("../"):rep(parent_count) .. target_path:sub(common_folder_length + 1)
	-- Otherwise a ":" in the first name would end a scheme, a "/" at the beginning would mean the root, and nothing would mean this document.
	if relative_path == "" or relative_path:sub(1, 1) == "/" or (relative_path:match("^[^/]*") or ""):find(":", 1, true) then relative_path = "./" .. relative_path end
	return relative_path .. (query and "?" .. query or "") .. (fragment and "#" .. fragment or "")
end

-- Returns what the destination of a link has to be after files got other URLs, such as by being moved or converted, so that it leads to the same file
-- as before. Returns nil if it's an invalid URL or find_url_after_move returns nil.
-- link_destination: As in the document, such as "../a.md#b" or a whole URL. Returned unchanged if it still leads to the right place.
-- document_url_before_move, document_url_after_move: Of the document that contains the link.
-- find_url_after_move: Returns the new URL of the file at a URL, or the same URL if the file stays there, or nil if there is no such file. The query and
--   fragment of the link are kept, so those of the returned URL don't matter.
function M.find_link_destination_after_move(link_destination, document_url_before_move, document_url_after_move, find_url_after_move)
	--: is(link_destination, String); is(document_url_before_move, Url); is(document_url_after_move, Url); is(find_url_after_move, Function({ Url }, { Optional(Url) }))
	--: returns(Optional(String))
	local target_url = M.resolve_reference(document_url_before_move, link_destination)
	if not target_url then return nil end
	local file_url = find_url_after_move(target_url)
	if not file_url then return nil end
	local moved_target_url = { scheme = file_url.scheme, userinfo = file_url.userinfo, host = file_url.host, port = file_url.port, path = file_url.path, query = target_url.query, fragment = target_url.fragment } --: is(moved_target_url, Url)
	local unchanged_target_url = M.resolve_reference(document_url_after_move, link_destination)
	if unchanged_target_url and M.serialize_url(unchanged_target_url) == M.serialize_url(moved_target_url) then return link_destination end
	return M.create_relative_url(document_url_after_move, moved_target_url)
end

return M
