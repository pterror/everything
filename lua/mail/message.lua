-- What a mail is on its way: RFC 5322, with MIME (RFC 2045 to 2047, RFC 2231).
--
--   message.read(tools, bytes) -> a mail.MailContent. message.take_apart(bytes) -> the same, with its attachments as a mail.NewMail has them. What can't be understood is left as it is: strangers wrote it
--   message.draft(bytes, mail) -> what was written there, as a mail.NewMail to go on with, and what of it that can't have. mail: the mail.Mail, for whom it's for
--   message.words(text) -> a header's value as UTF-8, whatever RFC 2047 has made of it
--   message.one_line(text) -> a header's value with a blank for each line break and the like, as message.write has it
--   message.write(mail, from, stamp) -> bytes. mail: a mail.NewMail; hidden recipients aren't named. from: a mail.Person
--     stamp: { unix_time, message_id, shows_hidden }: message_id: from message.new_id, or that of the same mail. shows_hidden: names them after all, in a draft
--   message.new_id(from, unique) -> a message_id. unique: letters and digits that no other mail has
--   message.reference(mail, message_id) -> the mail.Reference to a NewMail that was sent with it
--   message.day(seconds) -> "1-Jan-2026", in UTC
--
-- Characters: UTF-8, ASCII, ISO 8859-1 and Windows-1252. In any other set, what isn't ASCII becomes U+FFFD.
local days = require("times.days")
local hash = require("web.hash")
local http = require("net.http")
local json = require("web.json")
local mails = require("mail.mail")
local results = require("results")
local utf8 = require("unicode.utf8")
local percent_encoding = require("web.percent_encoding")

local M = {}

--: Headers = Map(String, String)
--: Apart = { text = Optional(String), html = Optional(String), attachments = List(mails.NewAttachment) }
--: Stamp = { unix_time = Number, message_id = String, shows_hidden = Optional(Boolean) }

-- How deep parts may be in parts.
local DEEPEST = 20
-- https://encoding.spec.whatwg.org/index-windows-1252.txt, 0x80 to 0x9F; browsers read ISO 8859-1 like that, too.
local WINDOWS = { 0x20AC, 0x81, 0x201A, 0x192, 0x201E, 0x2026, 0x2020, 0x2021, 0x2C6, 0x2030, 0x160, 0x2039, 0x152, 0x8D, 0x17D, 0x8F, 0x90, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x2DC, 0x2122, 0x161, 0x203A, 0x153, 0x9D, 0x17E, 0x178 }
--: is(WINDOWS, List(Number))
local WESTERN = { ["iso-8859-1"] = true, ["windows-1252"] = true, latin1 = true, ["us-ascii"] = true, ascii = true, [""] = true }
--: is(WESTERN, Set(String))

function M.to_utf8(text, set)
	--: is(text, String)
	--: is(set, String)
	--: returns(String)
	if not text:find("[\128-\255]") or json.is_utf8(text) and (set == "utf-8" or set == "utf8" or set == "us-ascii" or set == "") then return text end
	if WESTERN[set] then
		return (text:gsub("[\128-\255]", function(one)
			--: is(one, String)
			local code = one:byte() or 0
			return utf8.encode_code_point(WINDOWS[code - 127] or code)
		end))
	end
	if set == "utf-8" or set == "utf8" then
		local out = {}
		--: is(out, List(String))
		for i, code in ipairs((utf8.decode_lossy(text))) do out[i] = utf8.encode_code_point(code) end
		return table.concat(out)
	end
	return (text:gsub("[\128-\255]", "\239\191\189"))
end

local function from_equals(text)
	--: is(text, String)
	--: returns(String)
	return (text:gsub("=(%x%x)", function(digits)
		--: is(digits, String)
		return string.char(tonumber(digits, 16) or 0)
	end))
end

function M.decode_header_value(text)
	--: is(text, String)
	--: returns(String)
	-- raw: of the words before, as one character can be in two of them.
	local out, at, raw, raw_set = {}, 1, "", nil
	--: is(out, List(String)); is(raw_set, Optional(String))
	while true do
		local from, to, set, how, value = text:find("=%?([^%s?]+)%?([BbQq])%?([^%s?]*)%?=", at)
		if not from or not to or not set or not how or not value then break end
		set = set:lower():gsub("%*.*", "")
		local between = text:sub(at, from - 1)
		-- Blanks between two words aren't part of the text.
		if raw_set and between:find("^%s*$") then between = "" end
		if between ~= "" or set ~= raw_set then
			out[#out + 1] = M.to_utf8(raw, raw_set or "")
			raw = ""
		end
		out[#out + 1] = M.to_utf8(between, "")
		raw, raw_set = raw .. (how:lower() == "b" and hash.bytes_from_base64(value) or from_equals((value:gsub("_", " ")))), set
		at = to + 1
	end
	out[#out + 1] = M.to_utf8(raw, raw_set or "")
	out[#out + 1] = M.to_utf8(text:sub(at), "")
	return table.concat(out)
end

-- A header and what comes after it.
local function split(bytes)
	--: is(bytes, String)
	--: returns(Headers, String)
	local headers = {}
	--: is(headers, Headers)
	if bytes:find("^\r?\n") then return headers, (bytes:gsub("^\r?\n", "", 1)) end
	local stop, after = bytes:match("()\r?\n\r?\n()")
	local head = bytes:sub(1, (stop or #bytes + 1) - 1):gsub("\r?\n([ \t])", "%1")
	for line in head:gmatch("[^\r\n]+") do
		--: is(line, String)
		local name, value = line:match("^([^%s:]+)%s*:%s*(.-)%s*$")
		if name and value then
			name = name:lower()
			headers[name] = headers[name] or value
		end
	end
	return headers, after and bytes:sub(after) or ""
end

-- The value of a header such as Content-Type, and its parameters.
local function parameters(value)
	--: is(value, String)
	--: returns(String, Headers)
	local found, pieces = {}, {}
	--: is(found, Headers); is(pieces, Map(String, List(String)))
	local main = value:match("^%s*([^;%s]*)") or ""
	local at = (value:find(";", 1, true) or #value) + 1
	while at <= #value do
		local name, start = value:match("^[%s;]*([^=;%s]+)%s*=%s*()", at)
		if not name or not start then break end
		local text = nil
		--: is(text, Optional(String))
		if value:sub(start, start) == '"' then
			local stop = start + 1
			while stop <= #value and value:sub(stop, stop) ~= '"' do stop = stop + (value:sub(stop, stop) == "\\" and 2 or 1) end
			text, at = value:sub(start + 1, stop - 1):gsub("\\(.)", "%1"), stop + 1
		else
			text = value:match("^[^;%s]*", start) or ""
			at = start + #text
		end
		name = name:lower()
		-- RFC 2231: "name*0*", "name*1", ..., or "name*".
		local base, number, is_escaped = name:match("^([^*]+)%*(%d*)(%*?)$")
		if base and number then
			local list = pieces[base] or {}
			if number == "" or is_escaped == "*" then text = "%" .. (text or "") end
			list[(tonumber(number) or 0) + 1] = text or ""
			pieces[base] = list
		elseif text then found[name] = M.decode_header_value(text) end
	end
	for name, list in pairs(pieces) do
		local set, all = "", ""
		for i, one in ipairs(list) do
			if one:sub(1, 1) == "%" then
				one = one:sub(2)
				if i == 1 then
					local own, rest = one:match("^([^']*)'[^']*'(.*)$")
					if own and rest then set, one = own:lower(), rest end
				end
				one = percent_encoding.decode(one)
			end
			all = all .. one
		end
		found[name] = M.to_utf8(all, set)
	end
	return main:lower(), found
end

local function decoded(body, how)
	--: is(body, String)
	--: is(how, String)
	--: returns(String)
	if how == "base64" then return hash.bytes_from_base64(body) end
	if how == "quoted-printable" then return from_equals((body:gsub("[ \t]*(\r?\n)", "%1"):gsub("=\r?\n", ""))) end
	return body
end

local function parts_of(body, boundary)
	--: is(body, String)
	--: is(boundary, String)
	--: returns(List(String))
	local parts, from = {}, nil
	--: is(parts, List(String)); is(from, Optional(Number))
	local mark, at = "--" .. boundary, 1
	while true do
		local start, stop = body:find(mark, at, true)
		if not start or not stop then break end
		local before, last, after = body:sub(start - 1, start - 1), body:sub(stop + 1, stop + 2) == "--", body:match("^%-?%-?[ \t]*\r?\n()", stop + 1)
		if (start == 1 or before == "\n") and (last or after) then
			if from then parts[#parts + 1] = body:sub(from, start - 1):gsub("\r?\n$", "") end
			from = after
			if last then return parts end
		end
		at = stop + 1
	end
	if from then parts[#parts + 1] = body:sub(from) end
	return parts
end

function M.take_apart(bytes)
	--: is(bytes, String)
	--: returns(Apart)
	local content = { text = nil, html = nil, attachments = {} }
	--: is(content, Apart)
	local function read(part, depth)
		--: is(part, String)
		--: is(depth, Number)
		--: returns()
		local headers, body = split(part)
		local kind, more = parameters(headers["content-type"] or "text/plain")
		local place, about = parameters(headers["content-disposition"] or "")
		local boundary = more.boundary
		if kind:find("^multipart/") and boundary and depth < DEEPEST then
			for _, one in ipairs(parts_of(body, boundary)) do read(one, depth + 1) end
			return
		end
		body = decoded(body, (headers["content-transfer-encoding"] or ""):lower())
		local name = about.filename or more.name
		if place ~= "attachment" and not name and (kind == "text/plain" or kind == "text/html") then
			local text = M.to_utf8(body, (more.charset or ""):lower()):gsub("\r\n", "\n")
			-- Several are one after the other, as a list of recipients adds its footer.
			if kind == "text/plain" then content.text = (content.text or "") .. text else content.html = (content.html or "") .. text end
			return
		end
		content.attachments[#content.attachments + 1] = { name = name or "", content_type = kind, content = body }
	end
	read(bytes, 1)
	return content
end

function M.read(tools, bytes)
	--: is(tools, results.EventLoop)
	--: is(bytes, String)
	--: returns(mails.MailContent)
	local apart, attachments = M.take_apart(bytes), {}
	--: is(attachments, List(mails.Attachment))
	for i, one in ipairs(apart.attachments) do
		attachments[i] = { key = ("%d"):format(i), name = one.name, content_type = one.content_type, size_bytes = #one.content, read = function(told) return results.deliver_later(tools, told, results.success(one.content)) end }
	end
	return { text = apart.text, html = apart.html, attachments = attachments }
end

local function ids(text)
	--: is(text, String)
	--: returns(List(String))
	local all = {}
	--: is(all, List(String))
	for one in text:gmatch("<[^<>%s]+>") do all[#all + 1] = one end
	return all
end

function M.draft(bytes, mail)
	--: is(bytes, String)
	--: is(mail, mails.Mail)
	--: returns(mails.NewMail, List(results.DataLoss))
	local headers, content, losses = split(bytes), M.take_apart(bytes), {}
	--: is(losses, List(results.DataLoss))
	local function lose(what)
		--: is(what, String)
		--: returns()
		losses[#losses + 1] = { lost_item_description = what, reason = "new mails don't support that here" }
	end
	if content.html and content.html:lower():find("[\"'(]%s*cid:") then lose("the position of pictures in the text") end
	if headers["reply-to"] then lose("that replies go to " .. M.decode_header_value(headers["reply-to"])) end
	local answered, earlier = ids(headers["in-reply-to"] or ""), {}
	--: is(earlier, List(String))
	local last = answered[#answered]
	for _, one in ipairs(ids(headers.references or "")) do if one ~= last then earlier[#earlier + 1] = one end end
	local new = { recipients = mail.recipients, copy_recipients = mail.copy_recipients, hidden_recipients = mail.hidden_recipients, subject = mail.subject, text = content.text or "", html = content.html,
		attachments = content.attachments, replies_to = last and { message_id = last, earlier_message_ids = earlier } or nil } --: is(new, mails.NewMail)
	return new, losses
end

-- Nothing that somebody gives can begin another header.
function M.one_line(text)
	--: is(text, String)
	--: returns(String)
	return (text:gsub("[%c]+", " "))
end
local clean = M.one_line
local function encoded(text)
	--: is(text, String)
	--: returns(String)
	text = clean(text)
	if not text:find("[\128-\255]") and not text:find("=?", 1, true) and #text < 900 then return text end
	local out, at = {}, 1
	--: is(out, List(String))
	while at <= #text do
		local stop = math.min(at + 44, #text)
		-- A word has whole characters only.
		while stop < #text and stop > at and (text:byte(stop + 1) or 0) >= 128 and (text:byte(stop + 1) or 0) < 192 do stop = stop - 1 end
		out[#out + 1] = "=?utf-8?B?" .. hash.base64_from_bytes(text:sub(at, stop)) .. "?="
		at = stop + 1
	end
	return table.concat(out, "\r\n ")
end
local function persons(list)
	--: is(list, List(mails.Person))
	--: returns(String)
	local out = {}
	--: is(out, List(String))
	for i, one in ipairs(list) do
		local name, address = one.name, "<" .. clean(one.address) .. ">"
		if name == "" then out[i] = address
		elseif name:find("[^%w ]") and not name:find("[\128-\255]") then out[i] = '"' .. clean(name):gsub('[\\"]', "\\%0") .. '" ' .. address
		else out[i] = encoded(name) .. " " .. address end
	end
	return table.concat(out, ",\r\n ")
end
local function base64_lines(content)
	--: is(content, String)
	--: returns(String)
	return (hash.base64_from_bytes(content):gsub(("."):rep(76), "%0\r\n"))
end
local function parameter(text)
	--: is(text, String)
	--: returns(String)
	text = clean(text)
	if not text:find('[^%w%-._ ]') then return '="' .. text .. '"' end
	return "*=utf-8''" .. http.percent_encode(text)
end

local DAYS = { "Thu", "Fri", "Sat", "Sun", "Mon", "Tue", "Wed" }
local MONTHS = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }

local function date(seconds)
	--: is(seconds, Number)
	--: returns(String)
	local floor = math.floor
	seconds = floor(seconds)
	local day, rest = floor(seconds / 86400), seconds % 86400
	local year, month, day_of_month = days.date_from_day_number(day)
	return ("%s, %d %s %04d %02d:%02d:%02d +0000"):format(DAYS[day % 7 + 1] or "", day_of_month, MONTHS[month] or "", year,
		floor(rest / 3600), floor(rest / 60) % 60, rest % 60)
end

-- "1-Jan-2026", as IMAP has it.
function M.day(seconds)
	--: is(seconds, Number)
	--: returns(String)
	return (date(seconds):gsub("^%a+, (%d+) (%a+) (%d+) .*$", "%1-%2-%3"))
end

function M.new_id(from, unique)
	--: is(from, mails.Person)
	--: is(unique, String)
	--: returns(String)
	return "<" .. unique .. "@" .. clean(from.address:match("@(.*)$") or "localhost") .. ">"
end
function M.reference(mail, message_id)
	--: is(mail, mails.NewMail)
	--: is(message_id, String)
	--: returns(mails.Reference)
	local earlier, answered = {}, mail.replies_to
	--: is(earlier, List(String))
	if answered then
		for i, one in ipairs(answered.earlier_message_ids) do earlier[i] = one end
		earlier[#earlier + 1] = answered.message_id
	end
	return { message_id = message_id, earlier_message_ids = earlier }
end

function M.write(mail, from, stamp)
	--: is(mail, mails.NewMail)
	--: is(from, mails.Person)
	--: is(stamp, Stamp)
	--: returns(String)
	local lines = { "Date: " .. date(stamp.unix_time), "From: " .. persons({ from }) }
	local function add(name, value)
		--: is(name, String)
		--: is(value, String)
		--: returns()
		lines[#lines + 1] = name .. ": " .. value
	end
	if #mail.recipients > 0 then add("To", persons(mail.recipients)) end
	if #mail.copy_recipients > 0 then add("Cc", persons(mail.copy_recipients)) end
	if stamp.shows_hidden and #mail.hidden_recipients > 0 then add("Bcc", persons(mail.hidden_recipients)) end
	-- RFC 5322, section 3.6: a mail needs none of them.
	add("Subject", encoded(mail.subject))
	add("Message-ID", clean(stamp.message_id))
	local answered = mail.replies_to
	if answered then
		add("In-Reply-To", clean(answered.message_id))
		add("References", clean(table.concat(M.reference(mail, "").earlier_message_ids, " ")):gsub(" ", "\r\n "))
	end
	add("MIME-Version", "1.0")
	local function written(kind, content)
		--: is(kind, String)
		--: is(content, String)
		--: returns(String)
		return "Content-Type: " .. kind .. "; charset=utf-8\r\nContent-Transfer-Encoding: base64\r\n\r\n" .. base64_lines((content:gsub("\r?\n", "\r\n")))
	end
	local mark, html = "part-" .. stamp.message_id:gsub("[^%w]", ""):sub(1, 40), mail.html
	local text = written("text/plain", mail.text)
	if html then
		local own = mark .. "-either"
		local looks = written("text/html", html)
		-- The last is the best (RFC 2046, section 5.1.4).
		text = mail.text == "" and looks or 'Content-Type: multipart/alternative; boundary="' .. own .. '"\r\n\r\n--' .. own .. "\r\n" .. text .. "\r\n--" .. own .. "\r\n" .. looks .. "\r\n--" .. own .. "--"
	end
	if #mail.attachments == 0 then return table.concat(lines, "\r\n") .. "\r\n" .. text .. "\r\n" end
	add("Content-Type", 'multipart/mixed; boundary="' .. mark .. '"')
	local parts = { table.concat(lines, "\r\n") .. "\r\n", text }
	for _, one in ipairs(mail.attachments) do
		local kind, said = one.content_type:match("^([%w!#$&^_.+-]+/[%w!#$&^_.+-]+)(.*)$")
		-- Parameters such as "; method=REQUEST", which others need to see an invitation in it.
		for each in (said or ""):gmatch(";%s*([%w-]+=[%w!#$&^_.+-]+)") do kind = (kind or "") .. "; " .. each end
		parts[#parts + 1] = "Content-Type: " .. (kind or "application/octet-stream")
			.. "\r\nContent-Disposition: attachment; filename" .. parameter(one.name) .. "\r\nContent-Transfer-Encoding: base64\r\n\r\n" .. base64_lines(one.content)
	end
	return table.concat(parts, "\r\n--" .. mark .. "\r\n") .. "\r\n--" .. mark .. "--\r\n"
end

return M
