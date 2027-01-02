-- Serves a UI to browsers on other devices: the page and its files over HTTP, and its data over HTTP and WebSockets. Only devices that were
-- connected with an invitation link get anything (web.device_registry). docs/web.md describes the design.
--
-- Listens only on this computer unless the site has other addresses. TLS is left to a reverse proxy, such as `tailscale serve`. The proxy
-- has to pass on the Host header of the browser. It can pass on the path of the base URL or remove it.
--
-- The paths of a site, after the path of the base URL:
--   /, /enter.js, /enter: The page that exchanges the token of an invitation link for the secret path and the cookie of a device.
--   /DEVICE_PATH/…: What a connected device can request. Because of this path, URLs in the page have to be relative.
--     line: The WebSocket of web.shared_object_server.
--     told: The WebSocket of web.event_stream.
--     to/ADDRESS/METHOD, calls/KEY: Calls methods of objects (web.resource_server) and returns their results (web.call_registry).
--     content/ADDRESS?type=MEDIA_TYPE, content/ADDRESS?save=FILE_NAME: The content of a file, for elements and links that load it
--       themselves. Supports Range requests. With `save`, and for types that can contain scripts, the browser downloads it.
--     Everything else: SiteOptions.get_content.
local deflate = require("deflate")
local call_registry = require("web.call_registry")
local device_registry = require("web.device_registry")
local dns = require("net.dns")
local create_sha256 = require("object_store.incremental_sha256")
local websocket_frames = require("web.websocket_frames")
local hash = require("web.hash")
local http = require("web.http")
local percent_encoding = require("web.percent_encoding")
local shared_object_server = require("web.shared_object_server")
local memories = require("bind.memory")
local json = require("web.json")
local resource_server = require("web.resource_server")
local results = require("results")
local event_stream = require("web.event_stream")

--: extends(shared_object_server.Connection, event_stream.ConnectionListener)

local M = {}

local max, min = math.max, math.min

-- The IDs of 100,000 objects take 1.3 MB.
local MAX_MESSAGE_BYTES = 4 * 1024 * 1024
-- Maximum size of one read or write.
local MAX_TRANSFER_BYTES = 65536
-- Further connections are closed immediately.
local MAX_CONNECTIONS = 128
-- Maximum body of a call, such as a file. A page sends larger files in chunks.
local MAX_CALL_BODY_BYTES = 32 * 1024 * 1024
-- REQUEST_TIMEOUT_MS: How long a request may take to arrive. Starts again with each part of a large body.
-- WRITE_TIMEOUT_MS: Close the connection when no data could be sent for this long.
-- CLOSE_TIMEOUT_MS: How long to wait for the other end to close the connection after the response.
local REQUEST_TIMEOUT_MS, WRITE_TIMEOUT_MS, CLOSE_TIMEOUT_MS = 10000, 30000, 2000
-- For content that is read while it is sent.
-- CONTENT_CHUNK_BYTES: How much to read at once.
-- CONTENT_WRITE_TIMEOUT_MS: Replaces WRITE_TIMEOUT_MS. It is long because a paused media player stops receiving.
local CONTENT_CHUNK_BYTES, CONTENT_WRITE_TIMEOUT_MS = 2 ^ 18, 10 * 60 * 1000
-- How long a call may take to return its result, such as the entries of a folder on a remote computer.
local RESPONSE_TIMEOUT_MS = 10 * 60 * 1000
-- RFC 6455, section 1.3
local WEBSOCKET_HANDSHAKE_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
-- The maximum that browsers allow.
local COOKIE_MAX_AGE_SECONDS = 400 * 24 * 3600
-- Shorter bodies fit into one packet without compression.
local MIN_COMPRESSED_BYTES = 1000
-- The browser stores the response, but checks at each use whether it is still current.
local REVALIDATED_CACHE_CONTROL = "private, no-cache"

--: local HttpHeader = http.HttpHeader
-- A connection of linux.connections, which describes the functions.
--: Connection = { read = Method({ Number }, { Optional(String), Optional(String) }), write = Method({ String }, { Optional(Number), Optional(String) }), watch = Method({ Optional(Function({}, {})), Optional(String) }, {}), close = Method({}, {}), drop = Method({}, {}) }
--: Listener = { port = Number, close = Method({}, {}) }
-- is_cacheable: The browser may use the content for a year without checking it, so its URL has to change with it, as in web.page_files.
--   Must not be set for user data.
-- header_overrides: By header name, values that replace those of SECURITY_HEADERS. Content that the page shows in a frame needs another
--   Content-Security-Policy, because the default one doesn't allow that.
-- status: 200 if nil. With 204, the browser stays on the current page.
--: HttpContent = { media_type = String, body = String, is_cacheable = Optional(Boolean), header_overrides = Optional(Map(String, String)), status = Optional(Number) }
-- SharedObjectServer:read_initial_values() for one device.
--: InitialValuesReader = Function({ List(String) }, { String })
-- listen(port, on_connection, listen_address): The function that linux.listeners returns.
-- schedule(callback, time_ms): Calls back at this time of now_ms(). Replaces the earlier time of the callback; nil removes it.
-- now_ms(): A clock that never goes back. All timeouts use it.
-- now_unix_seconds(): The current time in seconds since 1970. Only used to show when a device was connected.
-- random(count): Returns cryptographically secure random bytes.
--: WebServerOptions = { listen = Function({ Number, Function({ Connection }, {}), Optional(String) }, { Optional(Listener), Optional(String) }), schedule = Function({ Function({}, {}), Optional(Number) }, {}), memory = memories.Memory, now_ms = Function({}, { Number }), now_unix_seconds = Function({}, { Number }), random_bytes = Function({ Number }, { String }), log = Function({ String }, {}) }
--: is_data_type(WebServerOptions)
-- origin: Such as "https://example.org". url_path_prefix: "" or a path such as "/files".
--: BaseUrl = { origin = String, url_path_prefix = String }
-- site_name: Part of the name of the cookie, because programs on the same host receive each other's cookies. Consists of lowercase letters,
--   digits and "-", and starts with a letter.
-- port: 0 for any free port.
-- listen_addresses: As for linux.listeners. If nil, only this computer can connect.
-- get_base_urls(port): Returns the URLs under which the site is reached, such as "https://machine.example.ts.net" or
--   "https://example.org/files/". The first one is used for links. Requests for other hosts are refused, except for IP addresses if the
--   site listens on a network.
-- get_content(path, device_id, read_initial_values): Returns the page for "/" and its files for other paths, or nil for a 404. Scripts in
--   the HTML don't run, only script files do.
-- get_root_writers(device_id): Returns the first objects of the paths for web.resource_server, or nil if the device has no access.
-- is_device_read_only(device_id): Whether methods that change something are missing for the device. If the function is nil, none are.
-- create_shared_objects, page_build_id, page_state_store, has_running_changes: As in web.shared_object_server.
-- on_device_replaced(replaced_device_id, new_device_id): A browser opened a new link, which ends its earlier access. Called while both devices exist.
--: DeviceReplacementListener = { on_device_replaced = Optional(Function({ String, String }, {})) }
--: is_data_type(DeviceReplacementListener)
-- saved_devices, save_devices: initial_devices and on_devices_changed of web.device_registry.
--: local json_codec_types = require("web.json_codec_types")
--: SiteOptions = { on_device_replaced = Optional(Function({ String, String }, {})), file_byte_range_codec = json_codec_types.FileByteRangeCodec, file_json_codec = json_codec_types.FileJsonCodec, site_name = String, port = Number, listen_addresses = Optional(List(String)), get_base_urls = Function({ Number }, { List(String) }), get_content = Function({ String, String, InitialValuesReader }, { Optional(HttpContent) }), get_root_writers = Optional(Function({ String }, { Optional(resource_server.RootWriters) })), is_device_read_only = Optional(Function({ String }, { Boolean })), create_shared_objects = Function({ String }, { shared_object_server.SharedObjects }), page_build_id = String, page_state_store = Optional(shared_object_server.PageStateStore), has_running_changes = Optional(Function({}, { Boolean })), saved_devices = Optional(device_registry.SavedDevices), save_devices = Optional(Function({ device_registry.SavedDevices }, {})) }
--: is_data_type(SiteOptions)
--: extends(SiteOptions, json_codec_types.FileByteRangeCodecNeed)
--: extends(SiteOptions, json_codec_types.FileJsonCodecNeed)
--: extends(SiteOptions, DeviceReplacementListener)

local SECURITY_HEADERS = {
	{ "Content-Security-Policy", "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' blob:; media-src 'self'; font-src 'self'; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'; frame-src 'self'" },
	{ "X-Content-Type-Options", "nosniff" }, { "Referrer-Policy", "no-referrer" }, { "Cross-Origin-Resource-Policy", "same-origin" },
	{ "Cross-Origin-Opener-Policy", "same-origin" },
}
--: is(SECURITY_HEADERS, List(HttpHeader))

-- For responses that only scripts of the page read. The other headers have no effect there and would add to the size of every response.
local DATA_SECURITY_HEADERS = { { "X-Content-Type-Options", "nosniff" }, { "Cross-Origin-Resource-Policy", "same-origin" } }
--: is(DATA_SECURITY_HEADERS, List(HttpHeader))

-- Returns the page for devices that aren't connected. The token of an invitation link is in the fragment of the URL, which browsers don't
-- send, so a script has to submit it. path_prefix: Of the base URL.
local function create_entry_page(path_prefix)
	--: is(path_prefix, String)
	--: returns(String)
	return [[<!DOCTYPE html>
<html lang="en">
<meta charset="utf-8">
<meta name="viewport" content="width=device-width">
<title>Not connected</title>
<p id="says">This device isn't connected. Create a new link on the computer and open it here.</p>
<script src="]] .. path_prefix .. [[/enter.js"></script>
</html>
]]
end
-- Stores the path of the device in localStorage, which is separate for each port. A cookie would reveal the path to other ports.
local ENTRY_SCRIPT = [[
const says = document.getElementById("says"), word = location.hash.slice(1), here = location.pathname;
const base = new URL(".", document.currentScript.src).pathname, name = base === "/" ? "path" : `path of ${base}`;
let kept = null;
try { kept = localStorage.getItem(name); } catch {}
const keep = (path) => { try { if (path) localStorage.setItem(name, path); else localStorage.removeItem(name); } catch {} };
const enter = async () => {
	says.textContent = "Connecting…";
	// Under the kept path the browser sends the key of the earlier connection, which the new one then replaces.
	const answer = await fetch(`${kept || base}enter`, { method: "POST", body: word });
	// The same link again, such as from the history.
	if (!answer.ok && kept && (await fetch(kept, { method: "HEAD" })).ok) return location.replace(kept);
	if (!answer.ok) return says.textContent = "This link has expired or was already used. Create a new one on the computer.";
	const path = await answer.text();
	keep(path);
	location.replace(path);
};
if (word) enter().catch(() => { says.textContent = "Can't reach the computer."; });
else if (kept && here === base) location.replace(kept);
else if (kept && here.startsWith(kept)) keep(null);
]]

-- end_offset: The offset after the last byte, or nil if the size is unknown.
--: ContentTransfer = { read_byte_range = Function({ Number, Number, results.ResultCallback(String) }, { results.Operation }), next_offset = Number, end_offset = Optional(Number), is_chunk_requested = Boolean }
--: IncompleteRequest = { request = http.HttpRequest, parts = List(String), missing_byte_count = Number }

-- Returns whether the host of the link is always the device that opens it, such as localhost. Such a link only leads here from this
-- computer, or through a tunnel such as that of SSH.
local function is_local_link(link)
	--: is(link, String)
	--: returns(Boolean)
	local host = link:match("^%l+://(%[[^%]]*%])") or link:match("^%l+://([^:/]+)") or ""
	return host == "localhost" or host:sub(-10) == ".localhost" or host == "[::1]" or host:find("^127%.%d+%.%d+%.%d+$") ~= nil
end
M.is_loopback_link = is_local_link

local HostedSite = {}
HostedSite.__index = HostedSite

-- One connection of a browser. Values of connection_state:
--   "request": The request is being received.
--   "asked": Waits for the result of a call, or for content to be opened.
--   "giving": Content is being read and sent.
--   "line": The connection is a WebSocket.
--   "ending": The rest of the data is being sent. After that, the other end is expected to close the connection.
--   "over": The connection is closed.
local HttpConnection = {}
HttpConnection.__index = HttpConnection

local function get_watch_mode(self)
	--: is(self, HttpConnection)
	--: returns(Optional(String))
	local content_transfer = self.content_transfer
	local wants_write, wants_read = #self.unsent_chunks > 0 or content_transfer ~= nil and not content_transfer.is_chunk_requested, not self.is_reading_paused
	return wants_write and (wants_read and "both" or "write") or wants_read and "read" or nil
end

-- discards_unsent: Also discard data that was already written to the connection but hasn't been delivered.
local function close_connection(self, discards_unsent)
	--: is(self, HttpConnection)
	--: is(discards_unsent, Optional(Boolean))
	--: returns()
	local websocket_listener, stop_waiting = self.websocket_listener, self.stop_waiting
	self.unsent_chunks, self.unsent_byte_count, self.content_transfer = {}, 0, nil
	self.connection_state = "over"
	if stop_waiting then
		self.stop_waiting = nil
		stop_waiting()
	end
	if websocket_listener then
		self.websocket_listener = nil
		websocket_listener:on_connection_closed()
	end
	if discards_unsent then self.connection:drop() else self.connection:close() end
	local http_connections = self.hosted_site.http_connections
	for index, http_connection in ipairs(http_connections) do
		if http_connection == self then
			table.remove(http_connections, index)
			break
		end
	end
end

local function update_watch(self)
	--: is(self, HttpConnection)
	--: returns()
	if self.connection_state == "over" then return end
	local mode = get_watch_mode(self)
	if mode == self.watch_mode then return end
	self.watch_mode = mode
	self.connection:watch(mode and function() self:on_ready() end or nil, mode)
end

-- Writes as much of the unsent data as the connection accepts.
local function write_pending(self)
	--: is(self, HttpConnection)
	--: returns()
	while true do
		local first_chunk = self.unsent_chunks[1]
		if not first_chunk then break end
		local written_count = self.connection:write((first_chunk:sub(self.written_offset + 1, self.written_offset + MAX_TRANSFER_BYTES)))
		if not written_count then return close_connection(self) end
		if written_count == 0 then break end
		self.written_offset, self.unsent_byte_count, self.last_progress_at_ms = self.written_offset + written_count, self.unsent_byte_count - written_count, self.now_ms()
		if self.written_offset == #first_chunk then
			table.remove(self.unsent_chunks, 1)
			self.written_offset = 0
		end
	end
	update_watch(self)
end

local function queue_bytes(self, bytes)
	--: is(self, HttpConnection)
	--: is(bytes, String)
	--: returns()
	if #self.unsent_chunks == 0 then self.last_progress_at_ms = self.now_ms() end
	self.unsent_chunks[#self.unsent_chunks + 1] = bytes
	self.unsent_byte_count = self.unsent_byte_count + #bytes
	write_pending(self)
end

local function close_after_write(self)
	--: is(self, HttpConnection)
	--: returns()
	if self.connection_state == "over" then return end
	self.connection_state, self.is_reading_paused, self.deadline_ms = "ending", false, self.now_ms() + CLOSE_TIMEOUT_MS
	update_watch(self)
	self.hosted_site:schedule_processing()
end

-- Closes a WebSocket with a close code and discards unsent data. If a part of a chunk was already sent, no close frame can follow it, and
-- the connection is closed without a code.
local function close_websocket(self, close_code)
	--: is(self, HttpConnection)
	--: is(close_code, Number)
	--: returns()
	if self.connection_state ~= "line" then return end
	if self.written_offset > 0 then return close_connection(self) end
	self.unsent_chunks, self.unsent_byte_count, self.websocket_listener = {}, 0, nil
	self.connection_state = "ending"
	queue_bytes(self, websocket_frames.encode_close_frame(close_code))
	close_after_write(self)
end

-- cache_policy: true if the browser may use the response for a year without checking it, a value for Cache-Control, or nil to not store it.
--   Only the browser may store it, not a proxy.
-- header_overrides: Values that replace those of security_headers, by header name.
-- security_headers: SECURITY_HEADERS if nil.
local function send_response(self, status, extra_headers, body, without_body, cache_policy, header_overrides, security_headers)
	--: is(self, HttpConnection)
	--: is(status, Number)
	--: is(extra_headers, List(HttpHeader))
	--: is(body, String)
	--: is(without_body, Optional(Boolean))
	--: is(cache_policy, Optional(OneOf(Boolean, String)))
	--: is(header_overrides, Optional(Map(String, String)))
	--: is(security_headers, Optional(List(HttpHeader)))
	--: returns()
	local headers = { { "Cache-Control", type(cache_policy) == "string" and cache_policy or cache_policy and "private, max-age=31536000, immutable" or "no-store" } }
	--: is(headers, List(HttpHeader))
	for _, header in ipairs(security_headers or SECURITY_HEADERS) do headers[#headers + 1] = { header[1], header_overrides and header_overrides[header[1]] or header[2] } end
	for _, header in ipairs(extra_headers) do headers[#headers + 1] = header end
	self.connection_state = "ending"
	queue_bytes(self, http.serialize_response(status, headers, body, without_body))
	close_after_write(self)
end

local function send_plain_text(self, status, text)
	--: is(self, HttpConnection)
	--: is(status, Number)
	--: is(text, String)
	--: returns()
	local headers = { { "Content-Type", "text/plain; charset=utf-8" } }
	--: is(headers, List(HttpHeader))
	send_response(self, status, headers, text)
end

-- Returns the next text message, or nil if none is complete. Answers pings and handles the end of the WebSocket. If it returns nil while
-- the WebSocket is open, it also resumes receiving.
local function read_next_message(self)
	--: is(self, HttpConnection)
	--: returns(Optional(String))
	local frame_reader, pong_payload = self.frame_reader, nil
	--: is(pong_payload, Optional(String))
	while self.connection_state == "line" do
		local message, error_message = nil, nil
		local is_success, caught_error_message = pcall(function()
			message = frame_reader:read_next_message()
		end)
		--: is(message, Optional(websocket_frames.WebSocketMessage))
		if not is_success then error_message = caught_error_message end
		if error_message then
			self.log("a page was refused: " .. error_message)
			local websocket_listener = self.websocket_listener
			if websocket_listener then websocket_listener:on_connection_closed() end
			close_websocket(self, 4000)
			return nil
		end
			-- Only the most recent ping needs an answer (RFC 6455, section 5.5.3).
		if message and message.discriminator == "ping" then
			pong_payload = message.data
		elseif message and message.discriminator == "close" then
			local websocket_listener = self.websocket_listener
			if websocket_listener then websocket_listener:on_connection_closed() end
			close_websocket(self, 1000)
			return nil
		else
			local text = message and message.discriminator == "text" and message.text or nil
			if text or not message then
				if pong_payload then queue_bytes(self, websocket_frames.encode_pong_frame(pong_payload)) end
				if text and self.connection_state == "line" then return text end
				if not message then
					self.is_reading_paused = false
					update_watch(self)
					return nil
				end
			end
		end
	end
	return nil
end

-- connect_listener(device_id, websocket): Returns the object that receives the events of the connection, or nil to refuse it.
local function open_websocket(self, request, device_id, connect_listener)
	--: is(connect_listener, Function({ String, event_stream.WebSocketConnection }, { Optional(event_stream.ConnectionListener) }))
	--: is(self, HttpConnection)
	--: is(request, http.HttpRequest)
	--: is(device_id, Optional(String))
	--: returns()
	local headers, hosted_site = request.headers, self.hosted_site
	local websocket_key = headers["sec-websocket-key"] or ""
	if request.method ~= "GET" or (headers.upgrade or ""):lower() ~= "websocket" or not (headers.connection or ""):lower():find("upgrade", 1, true)
		or headers["sec-websocket-version"] ~= "13" or #websocket_key ~= 24 or not websocket_key:find("^[%w+/]+==$") then
		return send_plain_text(self, 400, "Not a valid WebSocket request.")
	end
	self.connection_state, self.is_websocket = "line", true
	local upgrade_headers = { { "Upgrade", "websocket" }, { "Connection", "Upgrade" }, { "Sec-WebSocket-Accept", hash.base64_from_bytes(hash.sha1(websocket_key .. WEBSOCKET_HANDSHAKE_GUID)) } }
	--: is(upgrade_headers, List(HttpHeader))
	queue_bytes(self, http.serialize_response(101, upgrade_headers, ""))
	if self.connection_state ~= "line" then return end
	-- A page can't read the status of a refused WebSocket request, only a close code. So the connection is accepted first.
	if not device_id then
		-- The close frame can only be sent after the complete response.
		if #self.unsent_chunks > 0 then return close_connection(self) end
		return close_websocket(self, 4001)
	end
	self.frame_reader:add_bytes(request.bytes_after_request)
	self.is_reading_paused = true
	local websocket = {
		read_message = function() return read_next_message(self) end,
		send = function(text) queue_bytes(self, websocket_frames.encode_text_frame(text)) end,
		get_unsent_byte_count = function() return self.unsent_byte_count end,
		close = function(close_code) close_websocket(self, close_code) end,
	}
	--: is(websocket, event_stream.WebSocketConnection)
	local websocket_listener = connect_listener(device_id, websocket)
	self.websocket_listener = websocket_listener
	if not websocket_listener then return close_websocket(self, 1001) end
	hosted_site:schedule_processing()
end

-- Returns the base URL that matches the Host header of a request, or nil if the host isn't one of this site.
local function find_base_url(self, request)
	--: is(self, HostedSite)
	--: is(request, http.HttpRequest)
	--: returns(Optional(BaseUrl))
	local host = request.headers.host or ""
	for _, base_url in ipairs(self.base_urls) do
		if base_url.origin:match("//(.*)$") == host then return base_url end
	end
	-- IP addresses are safe from DNS rebinding, because no other site can have one as its host name.
	local ip_address = host:match("^%[([%x:.]+)%]") or host:match("^(%d+%.%d+%.%d+%.%d+)")
	local port = host:match("[%]%d]:(%d+)$") or "80"
	if self.is_reachable_from_network and ip_address and dns.parse_ip_address(ip_address) and port == ("%d"):format(self.port) then return { origin = "http://" .. host, url_path_prefix = "" } end
	return nil
end

-- Reads the next chunk of the content if the previous one has been sent. Has to be called at most once per turn of the event loop, so
-- that a large file doesn't delay everything else.
local function send_next_chunk(self)
	--: is(self, HttpConnection)
	--: returns()
	local content_transfer = self.content_transfer
	if not content_transfer or content_transfer.is_chunk_requested or #self.unsent_chunks > 0 then return end
	local end_offset = content_transfer.end_offset
	local byte_count = end_offset and min(CONTENT_CHUNK_BYTES, end_offset - content_transfer.next_offset) or CONTENT_CHUNK_BYTES
	content_transfer.is_chunk_requested = true
	local operation = content_transfer.read_byte_range(content_transfer.next_offset, byte_count, function(result)
		--: is(result, results.Result(String))
		if self.content_transfer ~= content_transfer then return end
		self.stop_waiting = nil
		content_transfer.is_chunk_requested = false
		-- The browser notices that the content is incomplete: it is shorter than Content-Length, or the last chunk is missing.
		if result.discriminator ~= "done" or end_offset and #result.value < byte_count then
			self.log("a file couldn't be sent to its end: " .. (result.discriminator ~= "done" and result.discriminator ~= "stopped" and result.error_message or "it's shorter than expected"))
			return close_connection(self, true)
		end
		local bytes = result.value
		content_transfer.next_offset = content_transfer.next_offset + #bytes
		local is_last_chunk = end_offset and content_transfer.next_offset >= end_offset or not end_offset and #bytes < byte_count
		if is_last_chunk then self.content_transfer = nil end
		queue_bytes(self, end_offset and bytes or http.encode_chunk(bytes) .. (is_last_chunk and http.LAST_CHUNK or ""))
		if is_last_chunk then close_after_write(self) end
	end)
	if self.content_transfer == content_transfer and content_transfer.is_chunk_requested then
		self.stop_waiting = operation.cancel
		update_watch(self)
	end
end

-- Browsers show PDF files with a built-in viewer, which doesn't start in a sandbox. Scripts in the file have no access to the page.
local PDF_MEDIA_TYPE = "application/pdf"

-- In an <img>, an SVG file can't run scripts or load other files. If its URL is opened directly, it is a document of its own. The policy
-- then puts it into a sandbox, without scripts and other files.
local SVG_MEDIA_TYPE, SVG_CONTENT_SECURITY_POLICY = "image/svg+xml", "default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; sandbox"

-- Returns whether content may be sent with this media type. Other types, such as HTML, could run scripts with all rights of the page.
local function is_displayable(media_type)
	--: is(media_type, String)
	--: returns(Boolean)
	return media_type == PDF_MEDIA_TYPE or media_type == SVG_MEDIA_TYPE or media_type:find("^video/[%w.+-]+$") ~= nil or media_type:find("^audio/[%w.+-]+$") ~= nil or media_type:find("^image/[%w.+-]+$") ~= nil and not media_type:find("svg", 1, true) and not media_type:find("xml", 1, true)
end

-- Sends the content, or the byte range that the request asks for. The head of this file describes the parameters of the query.
local function send_content(self, request, content_reader)
	--: is(self, HttpConnection); is(request, http.HttpRequest); is(content_reader, resource_server.ContentReader)
	--: returns()
	local query, size_bytes, entity_tag = "&" .. request.query, content_reader.size_bytes, content_reader.content_tag and '"' .. content_reader.content_tag .. '"'
	local media_type, download_name = percent_encoding.decode(query:match("&type=([^&]*)") or ""):lower(), percent_encoding.decode(query:match("&save=([^&]*)") or "")
	local headers = { { "Cache-Control", REVALIDATED_CACHE_CONTROL }, { "Content-Type", is_displayable(media_type) and media_type or "application/octet-stream" }, { "Content-Security-Policy", media_type == SVG_MEDIA_TYPE and SVG_CONTENT_SECURITY_POLICY or "default-src 'none'; " .. (media_type == PDF_MEDIA_TYPE and "frame-ancestors 'self'" or "sandbox") } } --: is(headers, List(HttpHeader))
	for _, header in ipairs(DATA_SECURITY_HEADERS) do headers[#headers + 1] = header end
	if download_name ~= "" or not is_displayable(media_type) then
		-- RFC 6266, section 4.3
		headers[#headers + 1] = { "Content-Disposition", "attachment" .. (download_name ~= "" and "; filename*=UTF-8''" .. download_name:gsub("[^%w._-]", function(character) return ("%%%02X"):format(character:byte() or 0) end) or "") }
	end
	if entity_tag then headers[#headers + 1] = { "ETag", entity_tag } end
	local status, start_offset, end_offset = 200, 0, size_bytes
	if size_bytes then
		headers[#headers + 1] = { "Accept-Ranges", "bytes" }
		local range_start, range_end = http.parse_range(request, size_bytes, entity_tag)
		if range_end == true then
			headers[#headers + 1] = { "Content-Range", ("bytes */%.0f"):format(size_bytes) }
			queue_bytes(self, http.serialize_response(416, headers, ""))
			return close_after_write(self)
		end
		if range_start and type(range_end) == "number" then
			status, start_offset, end_offset = 206, range_start, range_end
			headers[#headers + 1] = { "Content-Range", ("bytes %.0f-%.0f/%.0f"):format(start_offset, range_end - 1, size_bytes) }
		end
	end
	if entity_tag and status == 200 and request.headers["if-none-match"] == entity_tag then
		queue_bytes(self, http.serialize_response(304, headers, ""))
		return close_after_write(self)
	end
	self.connection_state, self.is_content_response, self.last_progress_at_ms = "giving", true, self.now_ms()
	local is_empty = request.method == "HEAD" or end_offset ~= nil and start_offset >= end_offset
	if not is_empty then
		local content_transfer = { read_byte_range = content_reader.read_byte_range, next_offset = start_offset, end_offset = end_offset, is_chunk_requested = false } --: is(content_transfer, ContentTransfer)
		self.content_transfer = content_transfer
	end
	queue_bytes(self, http.serialize_response_head(status, headers, end_offset and end_offset - start_offset))
	if is_empty and self.connection_state ~= "over" then close_after_write(self) end
end

-- Returns the path without that of the base URL, which a proxy may have removed or passed on.
local function path_without_prefix(self, request)
	--: is(self, HostedSite)
	--: is(request, http.HttpRequest)
	--: returns(String)
	local base_url, path = find_base_url(self, request), request.path
	local path_prefix = base_url and base_url.url_path_prefix or ""
	if path_prefix == "" then return path end
	if path == path_prefix then return "/" end
	return path:sub(1, #path_prefix + 1) == path_prefix .. "/" and path:sub(#path_prefix + 1) or path
end

-- Returns the body compressed and adds the header that says so, if it is worth compressing and the request accepts it.
local function gzip_json_response_body_if_request_accepts_it(self, request, response, headers, body)
	--: is(self, HttpConnection)
	--: is(request, http.HttpRequest)
	--: is(response, resource_server.HttpResponse)
	--: is(headers, List(HttpHeader))
	--: is(body, String)
	--: returns(String)
	if #body < MIN_COMPRESSED_BYTES or response.response_content_type ~= "application/json" or not http.accepts_encoding(request, "gzip") then return body end
	headers[#headers + 1] = { "Content-Encoding", "gzip" }
	return self.hosted_site.gzip(body)
end

-- is_cacheable: Let the browser store the response, and answer with a 304 if it already has the current one.
local function send_resource_response(self, request, response, is_cacheable)
	--: is(self, HttpConnection)
	--: is(request, http.HttpRequest)
	--: is(response, resource_server.HttpResponse)
	--: is(is_cacheable, Boolean)
	--: returns()
	local headers, body = { { "Content-Type", response.response_content_type } }, response.body
	--: is(headers, List(HttpHeader))
	if response.retry_after_seconds then headers[2] = { "Retry-After", ("%d"):format(response.retry_after_seconds) } end
	if not is_cacheable then
		body = gzip_json_response_body_if_request_accepts_it(self, request, response, headers, body)
		return send_response(self, response.status, headers, body, nil, nil, nil, DATA_SECURITY_HEADERS)
	end
	local cache_policy = response.is_response_immutable or REVALIDATED_CACHE_CONTROL
	-- A weak tag, because it is the same with and without compression.
	local entity_tag = 'W/"' .. hash.hex_from_bytes(self.hosted_site.calculate_sha256(body)):sub(1, 32) .. '"'
	headers[#headers + 1] = { "ETag", entity_tag }
	-- The browser keeps the stored values of headers that a 304 omits (RFC 9111, section 3.2).
	if request.headers["if-none-match"] == entity_tag then return send_response(self, 304, headers, "", nil, cache_policy, nil, {}) end
	headers[#headers + 1] = { "Vary", "Accept-Encoding" }
	body = gzip_json_response_body_if_request_accepts_it(self, request, response, headers, body)
	send_response(self, response.status, headers, body, nil, cache_policy, nil, DATA_SECURITY_HEADERS)
end

local function get_call_registry(self, device_id)
	--: is(self, HostedSite)
	--: is(device_id, String)
	--: returns(Optional(call_registry.CallRegistry))
	local get_root_writers, is_device_read_only, device_calls = self.get_root_writers, self.is_device_read_only, self.registries_by_device[device_id]
	if not device_calls then
		local root_writers = get_root_writers and get_root_writers(device_id)
		if not root_writers then return nil end
		device_calls = call_registry.new({ now_ms = self.now_ms, random_bytes = self.random, program_started_at_ms = self.started_at_ms, schedule_processing = function() self:schedule_processing() end,
			resource_server = resource_server.new({ file_byte_range_codec = self.file_byte_range_codec, file_json_codec = self.file_json_codec, root_writers = root_writers, log = self.log, create_change_key = not (is_device_read_only and is_device_read_only(device_id)) and function() return hash.hex_from_bytes(self.random(16)) end or nil }) })
		self.registries_by_device[device_id] = device_calls
	end
	device_calls:mark_used()
	return device_calls
end

-- Handles requests to "to/…" and "calls/…". path: Without the path of the device.
local function handle_resource_request(self, request, device_id, path)
	--: is(self, HttpConnection)
	--: is(request, http.HttpRequest)
	--: is(device_id, String)
	--: is(path, String)
	--: returns()
	local headers, is_change = request.headers, request.method == "POST"
	local device_calls = get_call_registry(self.hosted_site, device_id)
	if not device_calls then return send_plain_text(self, 404, "Not found.") end
	local encoded_address, method_name = path:match("^/to/([^/]+)/?([%w_]*)$")
	local call_key, path_suffix = path:match("^/calls/(%x+)(.*)$")
	local is_patient = not (headers.prefer or ""):find("respond-async", 1, true)
	local on_response = function(response)
		self.stop_waiting = nil
		if self.connection_state == "asked" then send_resource_response(self, request, response, response.status == 200 and response.response_sensitivity ~= "a password" and not is_change) end
	end --: is(on_response, call_registry.HttpResponseCallback)
	self.connection_state, self.deadline_ms = "asked", self.now_ms() + RESPONSE_TIMEOUT_MS
	local stop_waiting = nil
	--: is(stop_waiting, Optional(Function({}, {})))
	if call_key and #call_key == 32 and path_suffix == "/stop" and is_change then
		device_calls:cancel_call(call_key)
		return send_response(self, 204, {}, "", nil, nil, nil, DATA_SECURITY_HEADERS)
	elseif call_key and #call_key == 32 and path_suffix == "" and not is_change then stop_waiting = device_calls:find_response_or_block_call(call_key, is_patient, function(response)
			-- Not cacheable: the call can still be running, and its result is forgotten after a while.
			self.stop_waiting = nil
			if self.connection_state == "asked" then send_resource_response(self, request, response, false) end
		end)
	elseif not encoded_address or not method_name then return send_plain_text(self, 404, "Not found.")
	elseif is_change then
		local change_key, argument, parse_error_message = headers["idempotency-key"], nil, nil
		--: is(argument, Optional(json.Json))
		if change_key and not (change_key:find("^%x+$") and #change_key == 32) then return send_plain_text(self, 400, "Invalid key.") end
		-- An argument that is only text or bytes is sent as the body itself, not as JSON.
		if headers["content-type"] == "application/octet-stream" then argument = request.body
		elseif request.body ~= "" then argument, parse_error_message = json.parse_surrogateescape(request.body) end
		if parse_error_message then return send_plain_text(self, 400, "Invalid JSON.") end
		stop_waiting = device_calls:handle_post(change_key or hash.hex_from_bytes(self.hosted_site.random(16)), percent_encoding.decode(encoded_address), method_name, argument, is_patient, on_response)
	else stop_waiting = device_calls:handle_get(percent_encoding.decode(encoded_address), method_name, request.query, is_patient, on_response) end
	if self.connection_state == "asked" then self.stop_waiting = stop_waiting end
end

-- Handles requests to "content/…". The address is resolved for each request, with the same access rights as in all other requests of the
-- device.
local function handle_content_request(self, request, device_id, path)
	--: is(self, HttpConnection); is(request, http.HttpRequest); is(device_id, String); is(path, String)
	--: returns()
	local device_calls, encoded_address = get_call_registry(self.hosted_site, device_id), path:match("^/content/([^/]+)$")
	if not device_calls or not encoded_address then return send_plain_text(self, 404, "Not found.") end
	self.connection_state, self.deadline_ms = "asked", self.now_ms() + RESPONSE_TIMEOUT_MS
	local operation = device_calls:open_content(percent_encoding.decode(encoded_address), function(result)
		self.stop_waiting = nil
		if self.connection_state ~= "asked" then return end
		if result.discriminator ~= "done" then return send_plain_text(self, result.discriminator == "not now" and 503 or 404, result.discriminator ~= "stopped" and result.error_message or "It was stopped.") end
		send_content(self, request, result.value)
	end)
	if self.connection_state == "asked" then self.stop_waiting = operation.cancel end
end

-- The name of the cookie before the program was renamed. Devices that were connected then still send it.
local PREVIOUS_COOKIE_NAME = "key-everything"

-- Returns the ID of the device that sent the request, or nil; the device path in the URL, or ""; and the path after it. Without a device
-- path, the last result is the whole path.
local function identify_device(self, request)
	--: is(self, HttpConnection)
	--: is(request, http.HttpRequest)
	--: returns(Optional(String), String, String)
	local hosted_site, device_id = self.hosted_site, nil
	--: is(device_id, Optional(String))
	local full_path = path_without_prefix(hosted_site, request)
	local device_path, path = full_path:match("^/(%x+)(/.*)$")
	if not device_path or not path or #device_path ~= 32 then device_path, path = "", full_path end
	for _, cookie_name in ipairs({ hosted_site.cookie_name, PREVIOUS_COOKIE_NAME }) do for _, secret_key in ipairs(http.list_cookie_values(request, cookie_name)) do
		-- Anyone can send any number of cookies, so only those of the right length are hashed and compared.
		if not device_id and #secret_key == 64 then device_id = hosted_site.device_registry:find_device_id(device_path, secret_key) end
	end end
	return device_id, device_path, path
end

local function handle_request(self, request)
	--: is(self, HttpConnection)
	--: is(request, http.HttpRequest)
	--: returns()
	local hosted_site, headers = self.hosted_site, request.headers
	-- With DNS rebinding, any web page can point its own host name to this computer and would then count as the same origin.
	local base_url = find_base_url(hosted_site, request)
	if not base_url then return send_plain_text(self, 421, "Unknown host name.") end
	local is_same_origin = false
	for _, known_base_url in ipairs(hosted_site.base_urls) do if known_base_url.origin == headers.origin then is_same_origin = true end end
	is_same_origin = headers.origin == base_url.origin or is_same_origin and (headers.origin or ""):match("//(.*)$") == headers.host
	local full_path, entry_html = path_without_prefix(hosted_site, request), create_entry_page(base_url.url_path_prefix)
	if headers.origin and not is_same_origin then return send_plain_text(self, 403, "Requests from other sites aren't allowed.") end
	local device_id, device_path, path = identify_device(self, request)
	self.device_id = device_id
	if path == "/line" then
		if not is_same_origin then return send_plain_text(self, 403, "Requests from other sites aren't allowed.") end
		return open_websocket(self, request, device_id, function(connected_device_id, websocket) return hosted_site.shared_object_server:connect(connected_device_id, websocket) end)
	end
	if path == "/told" then
		if not is_same_origin then return send_plain_text(self, 403, "Requests from other sites aren't allowed.") end
		return open_websocket(self, request, device_id, function(connected_device_id, websocket) return hosted_site.event_stream:connect(connected_device_id, websocket) end)
	end
	-- Under the path of a device, the link replaces that device's connection.
	if path == "/enter" then
		if not is_same_origin then return send_plain_text(self, 403, "Requests from other sites aren't allowed.") end
		if request.method ~= "POST" then return send_plain_text(self, 405, "Only POST is allowed.") end
		local is_secure = (headers.origin or ""):sub(1, 6) == "https:"
		-- The cookie is only sent to this host and path, and only over HTTPS if it is Secure. So a private connection stays private.
		local new_device_path, secret_key = hosted_site.device_registry:register_device(request.body, headers["user-agent"] or "", is_secure or is_local_link(headers.origin or ""))
		if not new_device_path or not secret_key then return send_plain_text(self, 403, "This link has expired or was already used.") end
		if device_id then
			-- Removing a device closes its connections, and this one still has to send the answer.
			self.device_id = nil
			local new_device_id = hosted_site.device_registry:find_device_id(new_device_path, secret_key)
			if new_device_id and hosted_site.on_device_replaced then hosted_site.on_device_replaced(device_id, new_device_id) end
			hosted_site:remove_device(device_id)
		end
		new_device_path = base_url.url_path_prefix .. "/" .. new_device_path .. "/"
		local extra_headers = { { "Content-Type", "text/plain; charset=utf-8" },
			{ "Set-Cookie", hosted_site.cookie_name .. "=" .. secret_key .. ("; Max-Age=%d; Path=%s; HttpOnly; SameSite=Lax"):format(COOKIE_MAX_AGE_SECONDS, new_device_path) .. (is_secure and "; Secure" or "") } }
		--: is(extra_headers, List(HttpHeader))
		return send_response(self, 200, extra_headers, new_device_path)
	end
	if device_id and (path:find("^/to/") or path:find("^/calls/")) and (request.method == "GET" or request.method == "POST" and is_same_origin) then return handle_resource_request(self, request, device_id, path) end
	if device_id and path:find("^/content/") and (request.method == "GET" or request.method == "HEAD") then return handle_content_request(self, request, device_id, path) end
	if request.method ~= "GET" and request.method ~= "HEAD" then return send_plain_text(self, 405, "Only GET and HEAD are allowed.") end
	local without_body = request.method == "HEAD"
	local function send_page_content(status, media_type, body, is_immutable, header_overrides)
		--: is(status, Number)
		--: is(media_type, String)
		--: is(body, String)
		--: is(is_immutable, Optional(Boolean))
		--: is(header_overrides, Optional(Map(String, String)))
		--: returns()
		local content_headers = { { "Content-Type", media_type } }
		--: is(content_headers, List(HttpHeader))
		if (media_type:find("^text/") or media_type == "application/json") and #body >= MIN_COMPRESSED_BYTES then
			content_headers[2] = { "Vary", "Accept-Encoding" }
			if http.accepts_encoding(request, "gzip") then
				content_headers[3] = { "Content-Encoding", "gzip" }
				-- Immutable content is the same for all devices, so it is compressed only once.
				local compressed_body = hosted_site.compressed_bodies[body] or hosted_site.gzip(body)
				if is_immutable then hosted_site.compressed_bodies[body] = compressed_body end
				body = compressed_body
			end
		end
		send_response(self, status, content_headers, body, without_body, is_immutable, header_overrides)
	end
	if full_path == "/enter.js" then return send_page_content(200, "text/javascript; charset=utf-8", ENTRY_SCRIPT) end
	if full_path == "/" then return send_page_content(200, "text/html; charset=utf-8", entry_html) end
	-- The response is the same whether the device path is unknown or the cookie is wrong, so it doesn't reveal which paths exist.
	if not device_id then
		-- Clears what the browser stored before the device was removed.
		if device_path ~= "" then return send_response(self, 403, { { "Content-Type", "text/html; charset=utf-8" }, { "Clear-Site-Data", '"cache"' } }, entry_html, without_body) end
		return send_page_content(403, "text/html; charset=utf-8", entry_html)
	end
	local known_device_id = device_id
	local content = hosted_site.get_content(path, known_device_id, function(requested_readings) return hosted_site.shared_object_server:read_initial_values(known_device_id, requested_readings) end)
	-- get_content may have disconnected the device.
	if self.connection_state == "over" then return end
	if not content then return send_plain_text(self, 404, "Not found.") end
	send_page_content(content.status or 200, content.media_type, content.body, content.is_cacheable, content.header_overrides)
end

local function process_request(self, request)
	--: is(self, HttpConnection)
	--: is(request, http.HttpRequest)
	--: returns()
	self.received_text, self.incomplete_request = "", nil
	local is_success, error_message = pcall(function()
		handle_request(self, request)
	end)
	if not is_success then
		self.log("a request failed: " .. error_message)
		close_connection(self)
	end
end

function HttpConnection:on_ready()
	--: returns()
	local previous_unsent_byte_count = self.unsent_byte_count
	write_pending(self)
	-- The listener may be waiting for unsent data to become less.
	if self.connection_state == "line" and self.unsent_byte_count < previous_unsent_byte_count then self.hosted_site:schedule_processing() end
	send_next_chunk(self)
	if self.connection_state == "over" or self.is_reading_paused then return end
	local bytes = self.connection:read(MAX_TRANSFER_BYTES)
	-- The connection was closed or lost, which is normal for phones. The page connects again.
	if not bytes then return close_connection(self) end
	if bytes == "" then return end
	-- Each connection has only one request, so data after it is ignored.
	if self.connection_state == "asked" or self.connection_state == "giving" then return end
	if self.connection_state == "line" then
		self.frame_reader:add_bytes(bytes)
		-- Receive no more until the listener has read all complete messages.
		self.is_reading_paused = true
		update_watch(self)
		local websocket_listener = self.websocket_listener
		if websocket_listener then websocket_listener:on_data_received() end
		self.hosted_site:schedule_processing()
	elseif self.incomplete_request then
		local incomplete_request = self.incomplete_request
		if not incomplete_request then return end
		incomplete_request.parts[#incomplete_request.parts + 1] = bytes
		incomplete_request.missing_byte_count, self.deadline_ms = incomplete_request.missing_byte_count - #bytes, self.now_ms() + REQUEST_TIMEOUT_MS
		if incomplete_request.missing_byte_count > 0 then return end
		local request = incomplete_request.request
		request.body = table.concat(incomplete_request.parts)
		if incomplete_request.missing_byte_count < 0 then request.body = request.body:sub(1, incomplete_request.missing_byte_count - 1) end
		process_request(self, request)
	elseif self.connection_state == "request" then
		self.received_text = self.received_text .. bytes
		local request, missing_byte_count, error_message = nil, nil, nil
		--: is(missing_byte_count, Optional(Number))
		local is_success, caught_error_message = pcall(function()
			-- Only connected devices may send larger bodies, because they are kept in memory.
			request, missing_byte_count = http.parse_request(self.received_text, function(partial_request)
				local device_id, _, path = identify_device(self, partial_request)
				return device_id and partial_request.method == "POST" and path:find("^/to/") and MAX_CALL_BODY_BYTES or 0
			end)
		end)
		--: is(request, Optional(http.HttpRequest))
		if not is_success then error_message = caught_error_message end
		if error_message then return send_plain_text(self, 400, "Invalid request.") end
		local parsed_request = request
		if parsed_request and missing_byte_count and missing_byte_count > 0 then
			local incomplete_request = { request = parsed_request, parts = { parsed_request.body }, missing_byte_count = missing_byte_count } --: is(incomplete_request, IncompleteRequest)
			self.incomplete_request, self.received_text, self.deadline_ms = incomplete_request, "", self.now_ms() + REQUEST_TIMEOUT_MS
			self.hosted_site:schedule_processing()
		elseif parsed_request then process_request(self, parsed_request) end
	end
end

-- Requests a call of process_pending_work. If that is running, it schedules the next call at its end, so the request is also remembered in
-- is_processing_scheduled.
function HostedSite:schedule_processing()
	--: returns()
	self.is_processing_scheduled = true
	self.schedule(self.on_timer, self.now_ms())
end

local function accept_connection(self, connection)
	--: is(self, HostedSite)
	--: is(connection, Connection)
	--: returns()
	if #self.http_connections >= MAX_CONNECTIONS then return connection:close() end
	local now_ms, unsent_chunks = self.now_ms(), {}
	--: is(unsent_chunks, List(String))
	local http_connection = setmetatable({ hosted_site = self, connection = connection, connection_state = "request", received_text = "", frame_reader = websocket_frames.create_frame_reader(self.memory, MAX_MESSAGE_BYTES), websocket_listener = nil, stop_waiting = nil, incomplete_request = nil, content_transfer = nil, is_content_response = false,
		device_id = nil, unsent_chunks = unsent_chunks, written_offset = 0, unsent_byte_count = 0, last_progress_at_ms = now_ms, is_websocket = false, is_reading_paused = false, deadline_ms = now_ms + REQUEST_TIMEOUT_MS, watch_mode = nil,
		now_ms = self.now_ms, log = self.log }, HttpConnection)
	--: is(http_connection.websocket_listener, Optional(event_stream.ConnectionListener))
	--: is(http_connection.stop_waiting, Optional(Function({}, {})))
	--: is(http_connection.incomplete_request, Optional(IncompleteRequest)); is(http_connection.content_transfer, Optional(ContentTransfer))
	--: is(http_connection.device_id, Optional(String))
	--: is(http_connection.watch_mode, Optional(String))
	self.http_connections[#self.http_connections + 1] = http_connection
	update_watch(http_connection)
	self:schedule_processing()
end

local function copy_http_connections(self)
	--: is(self, HostedSite)
	--: returns(List(HttpConnection))
	local http_connections = {}
	--: is(http_connections, List(HttpConnection))
	for index, http_connection in ipairs(self.http_connections) do http_connections[index] = http_connection end
	return http_connections
end

local function process_pending_work(self)
	--: is(self, HostedSite)
	--: returns()
	if self.is_stopped then return end
	self.is_processing_scheduled = false
	local objects_wait_ms = self.shared_object_server:process_pending_work()
	local now_ms, next_time_ms = self.now_ms(), nil
	--: is(next_time_ms, Optional(Number))
	if objects_wait_ms then next_time_ms = now_ms + objects_wait_ms end
	local events_wait_ms = self.event_stream:process_pending_work()
	if events_wait_ms then next_time_ms = next_time_ms and min(next_time_ms, now_ms + events_wait_ms) or now_ms + events_wait_ms end
	local registries_by_device = {}
	--: is(registries_by_device, Map(String, call_registry.CallRegistry))
	for device_id, device_calls in pairs(self.registries_by_device) do registries_by_device[device_id] = device_calls end
	for device_id, device_calls in pairs(registries_by_device) do
		if device_calls:is_expired() then
			self.registries_by_device[device_id] = nil
			device_calls:close()
		else
			local calls_wait_ms = device_calls:process_pending_work()
			if calls_wait_ms then next_time_ms = next_time_ms and min(next_time_ms, now_ms + calls_wait_ms) or now_ms + calls_wait_ms end
		end
	end
	for _, http_connection in ipairs(copy_http_connections(self)) do
		local deadline_ms = nil
		--: is(deadline_ms, Optional(Number))
		if http_connection.connection_state ~= "line" then deadline_ms = http_connection.deadline_ms end
		if http_connection.is_content_response and (http_connection.content_transfer or #http_connection.unsent_chunks > 0) then deadline_ms = http_connection.last_progress_at_ms + CONTENT_WRITE_TIMEOUT_MS
		elseif #http_connection.unsent_chunks > 0 then deadline_ms = http_connection.connection_state == "line" and http_connection.last_progress_at_ms + WRITE_TIMEOUT_MS or max(http_connection.deadline_ms, http_connection.last_progress_at_ms + WRITE_TIMEOUT_MS) end
		if deadline_ms then
			if deadline_ms <= now_ms then close_connection(http_connection) else next_time_ms = next_time_ms and min(next_time_ms, deadline_ms) or deadline_ms end
		end
	end
	self.schedule(self.on_timer, self.is_processing_scheduled and now_ms or next_time_ms)
end

-- Returns the origin as browsers write it, in lower case and without the default port, or nil if the text isn't an HTTP or HTTPS origin.
local function parse_origin(text)
	--: is(text, String)
	--: returns(Optional(String))
	local scheme, host = text:lower():match("^(https?)://([%w._:%[%]-]+)/?$")
	if not scheme or not host then return nil end
	return scheme .. "://" .. (host:gsub(scheme == "https" and ":443$" or ":80$", ""))
end
M.parse_origin = parse_origin

-- Like parse_origin, but the URL can have a path.
local function parse_base_url(text)
	--: is(text, String)
	--: returns(Optional(BaseUrl))
	local origin_text, path = text:match("^(%a+://[^/]+)(.*)$")
	local origin = origin_text and parse_origin(origin_text)
	local path_prefix = (path or ""):gsub("/+$", "")
	-- Only characters that need no escaping in a URL, a cookie and HTML.
	if not origin or path_prefix ~= "" and not path_prefix:find("^/[%w._~/-]+$") then return nil end
	return { origin = origin, url_path_prefix = path_prefix }
end
M.parse_base_url = parse_base_url

local WebServer = {}
WebServer.__index = WebServer

function M.new(options)
	--: is(options, WebServerOptions)
	--: returns(WebServer)
	return setmetatable({ options = options }, WebServer)
end

-- Starts to serve a site. If only some of the addresses fail, serves the others, and error_messages of the result has the errors. Returns
-- nil and an error message if none works, or if site_name or a base URL is invalid.
function WebServer:host_site(site)
	--: is(site, SiteOptions)
	--: returns(Optional(HostedSite), Optional(String))
	local options = self.options
	if not site.site_name:find("^[a-z][a-z0-9-]*$") then return nil, "Not a valid site name: " .. site.site_name end
	local on_connection = function() end
	--: is(on_connection, Function({ Connection }, {}))
	local listeners, error_messages, port, is_reachable_from_network = {}, {}, site.port, false
	--: is(listeners, List(Listener))
	--: is(error_messages, List(String))
	for _, listen_address in ipairs(site.listen_addresses or { "localhost" }) do
		local listener, error_message = options.listen(port, function(connection) on_connection(connection) end, listen_address)
		if listener then
			listeners[#listeners + 1] = listener
			-- All listeners use the port of the first one, so that the URL is the same for all.
			if listener.port > 0 then port = listener.port end
			if listen_address ~= "localhost" and listen_address:sub(1, 1) ~= "/" then is_reachable_from_network = true end
		else error_messages[#error_messages + 1] = error_message or "Can't listen on " .. listen_address end
	end
	if #listeners == 0 then return nil, error_messages[1] or "No address to listen on." end
	local base_urls, http_connections = {}, {}
	--: is(base_urls, List(BaseUrl))
	--: is(http_connections, List(HttpConnection))
	for index, base_url_text in ipairs(site.get_base_urls(port)) do
		local base_url = parse_base_url(base_url_text)
		if not base_url then
			for _, listener in ipairs(listeners) do listener:close() end
			return nil, "Not a valid address: " .. base_url_text
		end
		base_urls[index] = base_url
	end
	local devices_of_site = device_registry.new({ random_bytes = options.random_bytes, now_ms = options.now_ms, now_unix_seconds = options.now_unix_seconds, initial_devices = site.saved_devices, on_devices_changed = site.save_devices })
	local compressed_bodies = {}
	--: is(compressed_bodies, Map(String, String))
	local registries_by_device = {}
	--: is(registries_by_device, Map(String, call_registry.CallRegistry))
	local function calculate_sha256(text)
		--: is(text, String)
		--: returns(String)
		local bytes, sha256_digest = options.memory.Bytes(max(1, #text)), create_sha256(options.memory)
		bytes:write_string(0, text)
		sha256_digest.add_memory_bytes(bytes, #text)
		return sha256_digest.finish_hash()
	end
	local process_work, schedule_processing = function() end, function() end
	--: is(process_work, Function({}, {}))
	--: is(schedule_processing, Function({}, {}))
	local function on_timer()
		--: returns()
		process_work()
	end
	local object_server = shared_object_server.new({ create_shared_objects = site.create_shared_objects, page_build_id = site.page_build_id, now_ms = options.now_ms, log = options.log, schedule_processing = function() schedule_processing() end, page_state_store = site.page_state_store, has_running_changes = site.has_running_changes })
	local find_call_registry = function() return nil end
	--: is(find_call_registry, Function({ String }, { Optional(call_registry.CallRegistry) }))
	local site_event_stream = event_stream.new({ find_call_registry = function(device_id) return find_call_registry(device_id) end, now_ms = options.now_ms, log = options.log, schedule_processing = function() schedule_processing() end })
	local hosted_site = setmetatable({ file_byte_range_codec = site.file_byte_range_codec, file_json_codec = site.file_json_codec, event_stream = site_event_stream, listeners = listeners, error_messages = error_messages, base_urls = base_urls, is_reachable_from_network = is_reachable_from_network, http_connections = http_connections, device_registry = devices_of_site, on_device_replaced = site.on_device_replaced, shared_object_server = object_server, get_content = site.get_content, gzip = deflate(options.memory).gzip, calculate_sha256 = calculate_sha256, get_root_writers = site.get_root_writers, is_device_read_only = site.is_device_read_only, registries_by_device = registries_by_device, random = options.random_bytes, started_at_ms = options.now_ms(), compressed_bodies = compressed_bodies,
		cookie_name = "key-" .. site.site_name, port = port, is_stopped = false, is_processing_scheduled = false, on_timer = on_timer, schedule = options.schedule, memory = options.memory, now_ms = options.now_ms,
		log = options.log }, HostedSite)
	process_work, schedule_processing = function() process_pending_work(hosted_site) end, function() hosted_site:schedule_processing() end
	find_call_registry = function(device_id) return get_call_registry(hosted_site, device_id) end
	on_connection = function(connection) accept_connection(hosted_site, connection) end
	return hosted_site
end

-- Returns a link that connects one device. It works once and for five minutes.
-- access_to_grant: As for DeviceRegistry:create_invitation_token().
-- base_url_text: The start of the link. If it is nil or invalid, the first base URL is used.
function HostedSite:create_invitation_link(access_to_grant, base_url_text)
	--: is(access_to_grant, Optional(String))
	--: is(base_url_text, Optional(String))
	--: returns(String)
	local first_base_url, requested_base_url = self.base_urls[1], base_url_text and parse_base_url(base_url_text)
	local base_url = requested_base_url or first_base_url
	return (base_url and base_url.origin .. base_url.url_path_prefix or "") .. "/#" .. self.device_registry:create_invitation_token(access_to_grant)
end

-- Returns how long an invitation link remains valid, or nil if it was used or has expired.
function HostedSite:find_remaining_link_ms(link)
	--: is(link, String)
	--: returns(Optional(Number))
	return self.device_registry:find_remaining_token_ms(link:match("#(%x+)$") or "")
end

function HostedSite:count_connected_pages(device_id)
	--: is(device_id, String)
	--: returns(Number)
	return self.shared_object_server:count_connected_pages(device_id)
end

-- Revokes the access of a device and closes all of its connections.
function HostedSite:remove_device(device_id)
	--: is(device_id, String)
	--: returns()
	self.device_registry:remove_device(device_id)
	self.shared_object_server:remove_device(device_id)
	self.event_stream:disconnect_device(device_id)
	local device_calls = self.registries_by_device[device_id]
	self.registries_by_device[device_id] = nil
	if device_calls then device_calls:close() end
	-- Also cancel responses that are still being sent.
	for _, http_connection in ipairs(copy_http_connections(self)) do
		if http_connection.device_id == device_id and not http_connection.is_websocket then close_connection(http_connection, true) end
	end
end

-- Closes all connections and stops listening. Devices stay connected for the next start, but unused invitation links become invalid.
function HostedSite:stop()
	--: returns()
	if self.is_stopped then return end
	self.is_stopped = true
	self.schedule(self.on_timer, nil)
	for _, listener in ipairs(self.listeners) do listener:close() end
	self.device_registry:revoke_invitations()
	self.shared_object_server:stop()
	self.event_stream:stop()
	for _, device_calls in pairs(self.registries_by_device) do device_calls:close() end
	self.registries_by_device = {}
	for _, http_connection in ipairs(copy_http_connections(self)) do close_connection(http_connection) end
end

--: extends(HostedSite, json_codec_types.FileByteRangeCodecNeed)
--: extends(HostedSite, json_codec_types.FileJsonCodecNeed)
M.HostedSite = HostedSite
M.WebServer = WebServer

return M
