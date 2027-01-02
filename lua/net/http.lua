-- An HTTP/1.1 client (RFC 9110, 9112) that opens one connection per request and delivers the response in pieces as it arrives.
local days = require("times.days")
local streams = require("net.streams")

local M = {}

--: HeaderField = { String, String }
-- target: Begins with "/". headers: Host, Content-Length and Connection are added. idle_timeout_ms: How long nothing may happen before the
-- request is given up, DEFAULT_IDLE_TIMEOUT_MS by default.
--: ClientRequest = { method = String, target = String, headers = List(HeaderField), body = String, idle_timeout_ms = Optional(Number) }
-- headers: By lowercase name. The values of a repeated header are joined with ", ".
--: ResponseHead = { status = Number, reason = String, headers = Map(String, String) }
-- complete: The whole response has arrived.
-- unreachable: The server didn't get the whole request head, so it can't have done anything.
-- interrupted: The server may have got the request, but the response is missing or incomplete.
-- invalid: The response isn't HTTP.
--: RequestEnding = { discriminator = OneOf("complete", "unreachable", "interrupted", "invalid"), error_message = String }
-- on_head: Called at most once. on_body_bytes: Called for each piece. on_ended: Called exactly once, unless the request was stopped.
-- on_upload_progress(sent_bytes, total_bytes): About the request body.
--: ResponseHandlers = { on_head = Function({ ResponseHead }, {}), on_body_bytes = Function({ String }, {}), on_ended = Function({ RequestEnding }, {}), on_upload_progress = Optional(Function({ Number, Optional(Number) }, {})) }
--: is_data_type(ResponseHandlers)
-- Decompresses gzip and deflate. push calls its callback with the decompressed bytes. Both functions return true, or nil and an error
-- message.
--: ContentDecoder = { push = Method({ String, Function({ String }, {}) }, { Optional(Boolean), Optional(String) }), finish = Method({}, { Optional(Boolean), Optional(String) }) }
--: HttpClientDependencies = { now_ms = Function({}, { Number }), schedule = Function({ Function({}, {}), Optional(Number) }, {}), decoder = Function({}, { ContentDecoder }) }
--: is_data_type(HttpClientDependencies)

local DEFAULT_IDLE_TIMEOUT_MS = 60000
-- The maximum size of a response head, and of a line in a chunked body.
local MAX_HEAD_BYTES, MAX_CHUNK_LINE_BYTES = 262144, 4096

-- Encodes everything as %XX except letters, digits, "-._~" and allowed_characters.
function M.percent_encode(text, allowed_characters)
	--: is(text, String)
	--: is(allowed_characters, Optional(String))
	--: returns(String)
	local allowed = allowed_characters or ""
	return (text:gsub("[^%w%-%._~]", function(character)
		--: is(character, String)
		if allowed:find(character, 1, true) then return character end
		return ("%%%02X"):format(character:byte() or 0)
	end))
end

-- Returns the targets of a Link header by relation (RFC 8288), such as { next = "/items?page=2" }. The first link of a relation counts.
function M.parse_link_header(header_value)
	--: is(header_value, String)
	--: returns(Map(String, String))
	local targets = {}
	--: is(targets, Map(String, String))
	for target, parameters in header_value:gmatch("<([^>]*)>([^<]*)") do
		local relations = parameters:match('[Rr][Ee][Ll]%s*=%s*"([^"]*)"') or parameters:match("[Rr][Ee][Ll]%s*=%s*([^%s;,]+)") or ""
		for relation in relations:gmatch("%S+") do
			if not targets[relation] then targets[relation] = target end
		end
	end
	return targets
end

local MONTHS = { Jan = 1, Feb = 2, Mar = 3, Apr = 4, May = 5, Jun = 6, Jul = 7, Aug = 8, Sep = 9, Oct = 10, Nov = 11, Dec = 12 }
--: is(MONTHS, Map(String, Number))

-- Reads a date such as "Sat, 03 Jan 2026 10:00:00 GMT". Returns nil for the two obsolete formats of RFC 9110, section 5.6.7.
function M.unix_seconds_from_http_date(date)
	--: is(date, String)
	--: returns(Optional(Number))
	local day, month, year, hour, minute, second = date:match("(%d%d) (%a%a%a) (%d%d%d%d) (%d%d):(%d%d):(%d%d) GMT")
	if not day or not month or not year or not hour or not minute or not second then return nil end
	local unix_day = days.day_number_from_date(tonumber(year) or 1970, MONTHS[month] or 1, tonumber(day) or 1)
	return unix_day * 86400 + (tonumber(hour) or 0) * 3600 + (tonumber(minute) or 0) * 60 + (tonumber(second) or 0)
end

-- Returns what Retry-After says, or nil if it's missing or can't be read.
function M.retry_after_ms_from_headers(headers, now_unix_seconds)
	--: is(headers, Map(String, String))
	--: is(now_unix_seconds, Number)
	--: returns(Optional(Number))
	local header_value = headers["retry-after"]
	if not header_value then return nil end
	if header_value:find("^%d+$") then return (tonumber(header_value) or 0) * 1000 end
	local retry_at_unix_seconds = M.unix_seconds_from_http_date(header_value)
	return retry_at_unix_seconds and math.max(0, retry_at_unix_seconds - now_unix_seconds) * 1000
end

-- Returns the head and the position after it, or nil if more has to arrive. Raises an error if it isn't HTTP.
local function parse_response_head(text)
	--: is(text, String)
	--: returns(Optional(ResponseHead), Number)
	local _, head_end = text:find("\r?\n\r?\n")
	if not head_end then
		if #text > MAX_HEAD_BYTES then error("a head without an end", 0) end
		return nil, 0
	end
	local status, reason, fields_start = text:match("^HTTP/1%.%d (%d%d%d) ?([^\r\n]*)\r?\n()")
	if not status or not reason or not fields_start then error("it isn't HTTP/1: " .. text:sub(1, 40):gsub("[^ -~]", "?"), 0) end
	local headers = {}
	--: is(headers, Map(String, String))
	for line in text:sub(fields_start, head_end):gmatch("([^\r\n]+)") do
		--: is(line, String)
		local name, value = line:match("^([^%s:]+)%s*:%s*(.-)%s*$")
		if name and value then
			name = name:lower()
			local earlier_value = headers[name]
			headers[name] = earlier_value and earlier_value .. ", " .. value or value
		end
	end
	return { status = tonumber(status) or 0, reason = reason, headers = headers }, head_end + 1
end

-- Decodes a chunked body. The returned function takes the next bytes, passes the content to on_bytes, and returns whether the body is
-- complete. It raises an error if the bytes aren't a chunked body.
local function create_chunk_decoder(on_bytes)
	--: is(on_bytes, Function({ String }, {}))
	--: returns(Function({ String }, { Boolean }))
	local input, remaining_bytes, state = "", 0, "size"
	return function(bytes)
		--: is(bytes, String)
		input = input .. bytes
		while true do
			if state == "data" then
				local piece = input:sub(1, remaining_bytes)
				if #piece > 0 then on_bytes(piece) end
				input, remaining_bytes = input:sub(#piece + 1), remaining_bytes - #piece
				if remaining_bytes > 0 then return false end
				state = "after"
			end
			local line, next_position = input:match("^([^\r\n]*)\r?\n()")
			if not line or not next_position then
				if #input > MAX_CHUNK_LINE_BYTES then error("a chunk without a length", 0) end
				return false
			end
			input = input:sub(next_position)
			if state == "size" then
				remaining_bytes = tonumber(line:match("^%x+") or "", 16) or error("a chunk without a length", 0)
				state = remaining_bytes == 0 and "trailer" or "data"
			elseif state == "after" then
				state = "size"
			elseif line == "" then
				return true
			end
		end
	end
end

-- Sends a request and calls the handlers from the event loop. Redirects aren't followed, because they can lead to a place that the caller
-- didn't allow: they're delivered like any other response. Returns a function that stops the request. No handler is called after that. It
-- returns whether the server may have got the request.
function M.send_request(dependencies, connector, request, handlers)
	--: is(dependencies, HttpClientDependencies)
	--: is(connector, streams.Connector)
	--: is(request, ClientRequest)
	--: is(handlers, ResponseHandlers)
	--: returns(Function({}, { Boolean }))
	local link, has_ended, is_sent = nil, false, false
	--: is(link, Optional(streams.Link))
	local idle_timeout_ms = request.idle_timeout_ms or DEFAULT_IDLE_TIMEOUT_MS
	local cancel_opening = function() end
	local on_idle_timeout

	local function finish(discriminator, error_message)
		--: is(discriminator, OneOf("complete", "unreachable", "interrupted", "invalid"))
		--: is(error_message, String)
		--: returns()
		if has_ended then return end
		has_ended = true
		dependencies.schedule(on_idle_timeout, nil)
		if link then link:close() end
		handlers.on_ended({ discriminator = discriminator, error_message = error_message })
	end
	function on_idle_timeout()
		if not link then cancel_opening() end
		finish(is_sent and "interrupted" or "unreachable", "no data for " .. idle_timeout_ms / 1000 .. " s")
	end
	local function restart_idle_timeout() dependencies.schedule(on_idle_timeout, dependencies.now_ms() + idle_timeout_ms) end

	local head_bytes, head, remaining_bytes, decode_chunks = "", nil, nil, nil
	--: is(head, Optional(ResponseHead))
	--: is(remaining_bytes, Optional(Number))
	--: is(decode_chunks, Optional(Function({ String }, { Boolean })))
	local decoder = nil
	--: is(decoder, Optional(ContentDecoder))

	local function deliver_body(bytes)
		--: is(bytes, String)
		--: returns()
		if has_ended or bytes == "" then return end
		if not decoder then return handlers.on_body_bytes(bytes) end
		local ok, error_message = decoder:push(bytes, function(decoded)
			if not has_ended then handlers.on_body_bytes(decoded) end
		end)
		if not ok then error(error_message or "it can't be unpacked", 0) end
	end
	local function complete()
		if decoder then
			local ok, error_message = decoder:finish()
			if not ok then return finish("interrupted", error_message or "") end
		end
		finish("complete", "")
	end
	local function receive_body(bytes)
		--: is(bytes, String)
		--: returns()
		if decode_chunks then
			if decode_chunks(bytes) then complete() end
		elseif remaining_bytes then
			local expected_bytes = remaining_bytes
			local body_bytes = bytes:sub(1, expected_bytes)
			local still_expected = expected_bytes - #body_bytes
			remaining_bytes = still_expected
			deliver_body(body_bytes)
			if still_expected == 0 then complete() end
		else
			deliver_body(bytes)
		end
	end
	local function receive_head()
		while not head and not has_ended do
			local parsed_head, body_start = parse_response_head(head_bytes)
			if not parsed_head then return end
			head_bytes = head_bytes:sub(body_start)
			-- Interim responses (1xx) come before the final one (RFC 9110, section 15.2).
			if parsed_head.status >= 200 then
				head = parsed_head
				local headers = parsed_head.headers
				local content_coding = (headers["content-encoding"] or "identity"):lower()
				if content_coding == "gzip" or content_coding == "x-gzip" or content_coding == "deflate" then decoder = dependencies.decoder()
				elseif content_coding ~= "identity" then error("packed as " .. content_coding, 0) end
				-- RFC 9112, section 6.3.
				if request.method == "HEAD" or parsed_head.status == 204 or parsed_head.status == 304 then remaining_bytes = 0 decoder = nil
				elseif (headers["transfer-encoding"] or ""):lower():find("chunked", 1, true) then decode_chunks = create_chunk_decoder(deliver_body)
				else remaining_bytes = tonumber(headers["content-length"]) end
				handlers.on_head(parsed_head)
				if has_ended then return end
				local first_body_bytes = head_bytes
				head_bytes = ""
				if remaining_bytes == 0 then return complete() end
				if first_body_bytes ~= "" then receive_body(first_body_bytes) end
			end
		end
	end

	cancel_opening = connector.open(function(stream, error_message)
		if has_ended then return end
		if not stream then return finish("unreachable", error_message or "") end
		local head_parts = { request.method .. " " .. request.target .. " HTTP/1.1\r\nHost: " .. connector.name:gsub(":80$", ""):gsub(":443$", "") .. "\r\n" }
		--: is(head_parts, List(String))
		for _, header in ipairs(request.headers) do
			if header[1]:find("[^%w!#$%%&'*+.^_`|~-]") or header[2]:find("[%z\r\n]") then return finish("unreachable", "not a header: " .. header[1]) end
			head_parts[#head_parts + 1] = header[1] .. ": " .. header[2] .. "\r\n"
		end
		if request.body ~= "" or request.method == "POST" or request.method == "PUT" or request.method == "PATCH" then
			head_parts[#head_parts + 1] = "Content-Length: " .. #request.body .. "\r\n"
		end
		head_parts[#head_parts + 1] = "Connection: close\r\n\r\n"
		local request_head = table.concat(head_parts)
		local sent_bytes = 0
		local opened_link = streams.create_link(stream, {
			on_data = function(bytes)
				if has_ended then return end
				restart_idle_timeout()
				local ok, parse_error = pcall(function()
					if head then receive_body(bytes) else head_bytes = head_bytes .. bytes receive_head() end
				end)
				-- An error after the end comes from a handler, not from the response.
				if not ok and has_ended then error(parse_error or "", 0) end
				if not ok then finish("invalid", parse_error) end
			end,
			on_ended = function(reason)
				if has_ended then return end
				-- Without a length, the body ends when the connection closes.
				if head and not remaining_bytes and not decode_chunks and reason == "closed" then return complete() end
				finish(is_sent and "interrupted" or "unreachable", reason == "closed" and "the connection ended early" or reason)
			end,
			on_bytes_sent = function(byte_count)
				restart_idle_timeout()
				sent_bytes = sent_bytes + byte_count
				-- From the first byte of the body on, the server can act on the request.
				if sent_bytes >= #request_head then is_sent = true end
				local on_upload_progress = handlers.on_upload_progress
				if on_upload_progress and request.body ~= "" then on_upload_progress(math.max(0, sent_bytes - #request_head), #request.body) end
			end,
		})
		link = opened_link
		opened_link:send(request_head)
		opened_link:send(request.body)
	end)
	restart_idle_timeout()
	return function()
		if has_ended then return is_sent end
		has_ended = true
		dependencies.schedule(on_idle_timeout, nil)
		if link then link:close() else cancel_opening() end
		return is_sent
	end
end

return M
