-- Receives HTTP/1.1 requests from anyone and sends the responses of an HttpRequestHandler. Neither the number of connections nor what they
-- send or don't read makes the server use more than a fixed amount of memory, or keeps others from being served.
--
-- Each connection has one request. If there are too many connections, a new one replaces the one whose client has done nothing for the
-- longest time. Connections that wait for something else than their client aren't replaced.
--: local compressed_streams = require("files.decompressed_random_access")
local dns = require("net.dns")
local http = require("web.http")
--: local http_request_handlers = require("web.http_request_handler")
local results = require("results")
--: local web_servers = require("web.server")

--: local Connection = web_servers.Connection
--: local Listener = web_servers.Listener

-- Each connection can keep MAX_RECEIVED_BYTES and one chunk of a response.
local MAX_CONNECTIONS = 512
-- Maximum size of one read or write.
local MAX_TRANSFER_BYTES = 65536
-- REQUEST_TIMEOUT_MS: How long the whole head of a request may take to arrive.
-- WRITE_TIMEOUT_MS: How long a client may receive nothing. It is long because a paused media player stops receiving.
-- CLOSE_TIMEOUT_MS: How long to wait for the client to close the connection after the response. If the server closed it first while
--   something from the client is unread, the end of the response could be lost.
local REQUEST_TIMEOUT_MS, WRITE_TIMEOUT_MS, CLOSE_TIMEOUT_MS = 10000, 10 * 60 * 1000, 2000
-- How much a client may send after the head of its request, until the response is complete. It's discarded.
local MAX_DISCARDED_BYTES = 65536

-- listen_for_connections: As Computer.listen_for_incoming_connections.
-- public_listen_addresses: As for linux.listeners.
-- requested_port: 0 for any free port.
-- allowed_host_names: In lower case. The names in the URLs under which the server is reached, besides "localhost" and IP addresses.
--: PublicHttpServerOptions = { listen_for_connections = Function({ Number, Function({ Connection }, {}), Optional(String) }, { Optional(Listener), Optional(String) }), public_listen_addresses = List(String), requested_port = Number,
--:   allowed_host_names = List(String), http_request_handler = http_request_handlers.HttpRequestHandler }
--: is_data_type(PublicHttpServerOptions)

-- served_connection_state:
--   "receiving request"
--   "waiting for response": From the HttpRequestHandler.
--   "sending response"
--   "waiting for close": The response is sent, and the client is expected to close the connection.
--   "closed"
-- connection_deadline_ms: When the connection is closed unless something happens before.
-- received_text: The request so far.
-- unsent_text, sent_byte_count: What to write next, and how much of it was written.
-- response_operation: Of the handler or the body stream.
--: ServedConnection = { client_connection = Connection, served_connection_state = OneOf("receiving request", "waiting for response", "sending response", "waiting for close", "closed"), last_progress_at_ms = Number, connection_deadline_ms = Number,
--:   received_text = String, discarded_byte_count = Number, unsent_text = String, sent_byte_count = Number, unread_body_stream = Optional(compressed_streams.ChunkStream), is_body_chunked = Boolean,
--:   response_operation = Optional(results.Operation) }

local PublicHttpServer = {} --: is_interface(PublicHttpServer)
PublicHttpServer.listening_port = {} --: is_interface_field(PublicHttpServer.listening_port, Number)
function PublicHttpServer.close_http_server()
	--: returns()
end

local M = { PublicHttpServer = PublicHttpServer }

-- Returns the host name or IP address of a Host header in lower case, or nil if it's invalid. An IPv6 address is in brackets.
local function host_name_from_header(host_header)
	--: is(host_header, String)
	--: returns(Optional(String))
	local host_name, rest = host_header:lower():match("^(%[[%x:.]+%])(.*)$")
	if not host_name or not rest then host_name, rest = host_header:lower():match("^([%w._-]+)(.*)$") end
	if not host_name or not rest or rest ~= "" and not rest:find("^:%d*$") then return nil end
	return (host_name:gsub("%.$", ""))
end

-- With DNS rebinding, any web page can point its own host name to this computer and would then count as the same origin. IP addresses are
-- safe from that, because no other site can have one as its host name.
local function is_allowed_host(host_header, allowed_host_names)
	--: is(host_header, String); is(allowed_host_names, List(String))
	--: returns(Boolean)
	local host_name = host_name_from_header(host_header)
	if not host_name then return false end
	if host_name == "localhost" or host_name:sub(-10) == ".localhost" or dns.parse_ip_address(host_name) then return true end
	for _, allowed_host_name in ipairs(allowed_host_names) do if allowed_host_name == host_name then return true end end
	return false
end

-- Returns nil and an error message if it can't listen on one of the addresses.
function M.start_public_http_server(event_loop, log, options)
	--: is(event_loop, results.EventLoop); is(log, Function({ String }, {})); is(options, PublicHttpServerOptions)
	--: returns(Optional(PublicHttpServer), Optional(String))
	local served_connections, next_deadline_check_at_ms = {}, math.huge --: is(served_connections, List(ServedConnection))

	local function close_connection(served_connection, discards_unsent)
		--: is(served_connection, ServedConnection); is(discards_unsent, Boolean)
		--: returns()
		if served_connection.served_connection_state == "closed" then return end
		served_connection.served_connection_state = "closed"
		for index, other_connection in ipairs(served_connections) do
			if other_connection == served_connection then
				table.remove(served_connections, index)
				break
			end
		end
		if discards_unsent then served_connection.client_connection:drop() else served_connection.client_connection:close() end
		local response_operation, response_body_stream = served_connection.response_operation, served_connection.unread_body_stream
		served_connection.response_operation, served_connection.unread_body_stream, served_connection.unsent_text = nil, nil, ""
		if response_operation then response_operation.cancel() end
		if response_body_stream then response_body_stream.close_chunk_stream() end
	end

	local function close_overdue_connections()
		--: returns()
		local now_ms, overdue_connections = event_loop.now_ms(), {} --: is(overdue_connections, List(ServedConnection))
		next_deadline_check_at_ms = math.huge
		for _, served_connection in ipairs(served_connections) do
			if served_connection.connection_deadline_ms <= now_ms then overdue_connections[#overdue_connections + 1] = served_connection
			else next_deadline_check_at_ms = math.min(next_deadline_check_at_ms, served_connection.connection_deadline_ms) end
		end
		if next_deadline_check_at_ms < math.huge then event_loop.schedule(close_overdue_connections, next_deadline_check_at_ms) end
		for _, served_connection in ipairs(overdue_connections) do close_connection(served_connection, served_connection.served_connection_state == "sending response") end
	end
	local function record_progress(served_connection, timeout_ms)
		--: is(served_connection, ServedConnection); is(timeout_ms, Number)
		--: returns()
		served_connection.last_progress_at_ms = event_loop.now_ms()
		served_connection.connection_deadline_ms = served_connection.last_progress_at_ms + timeout_ms
		if served_connection.connection_deadline_ms < next_deadline_check_at_ms then
			next_deadline_check_at_ms = served_connection.connection_deadline_ms
			event_loop.schedule(close_overdue_connections, next_deadline_check_at_ms)
		end
	end

	local on_connection_ready = nil --: is(on_connection_ready, Optional(Function({ ServedConnection }, {})))
	local function update_watch(served_connection)
		--: is(served_connection, ServedConnection)
		--: returns()
		if served_connection.served_connection_state == "closed" then return end
		served_connection.client_connection:watch(function()
			-- The event loop logs the error and goes on, but it doesn't know the connection.
			local is_success, error_message = pcall(function()
				if on_connection_ready then on_connection_ready(served_connection) end
			end)
			if not is_success then
				close_connection(served_connection, true)
				error(error_message, 0)
			end
		end, served_connection.unsent_text ~= "" and "both" or "read")
	end
	local function send_text(served_connection, text)
		--: is(served_connection, ServedConnection); is(text, String)
		--: returns()
		served_connection.unsent_text, served_connection.sent_byte_count = text, 0
		record_progress(served_connection, WRITE_TIMEOUT_MS)
		update_watch(served_connection)
	end

	-- Called when everything before it has been written.
	local function send_next_chunk(served_connection)
		--: is(served_connection, ServedConnection)
		--: returns()
		local response_body_stream = served_connection.unread_body_stream
		if not response_body_stream then
			served_connection.served_connection_state = "waiting for close"
			record_progress(served_connection, CLOSE_TIMEOUT_MS)
			return update_watch(served_connection)
		end
		-- So that writing isn't called for while the chunk is read.
		update_watch(served_connection)
		local is_chunk_read = false
		local operation = response_body_stream.read_next_chunk(function(chunk_result)
			is_chunk_read = true
			served_connection.response_operation = nil
			if served_connection.served_connection_state ~= "sending response" then return end
			if chunk_result.discriminator ~= "done" then
				-- The client notices that the content is incomplete: it's shorter than Content-Length, or the last chunk is missing.
				if chunk_result.discriminator == "stopped" then return close_connection(served_connection, true) end
				log("a response couldn't be sent to its end: " .. results.error_message_from_result(chunk_result))
				return close_connection(served_connection, true)
			end
			local chunk = chunk_result.value
			if chunk ~= "" then return send_text(served_connection, served_connection.is_body_chunked and http.encode_chunk(chunk) or chunk) end
			served_connection.unread_body_stream = nil
			response_body_stream.close_chunk_stream()
			if served_connection.is_body_chunked then send_text(served_connection, http.LAST_CHUNK) else send_next_chunk(served_connection) end
		end)
		if not is_chunk_read then served_connection.response_operation = operation end
	end

	local function start_response(served_connection, response)
		--: is(served_connection, ServedConnection); is(response, http_request_handlers.StreamedHttpResponse)
		--: returns()
		local status, content_length = response.response_status, response.response_content_length
		served_connection.served_connection_state, served_connection.unread_body_stream = "sending response", response.response_body_stream
		served_connection.is_body_chunked = content_length == nil
		if status == 304 then return send_text(served_connection, http.serialize_response(304, response.response_headers, "")) end
		send_text(served_connection, http.serialize_response_head(status, response.response_headers, content_length))
	end
	local function send_error(served_connection, status, message)
		--: is(served_connection, ServedConnection); is(status, Number); is(message, String)
		--: returns()
		local headers = { { "Content-Type", "text/plain; charset=utf-8" } } --: is(headers, List(http.HttpHeader))
		served_connection.served_connection_state = "sending response"
		send_text(served_connection, http.serialize_response(status, headers, message .. "\n"))
	end

	local function handle_request_head(served_connection, header_end_position)
		--: is(served_connection, ServedConnection); is(header_end_position, Number)
		--: returns()
		local parsed_request = nil --: is(parsed_request, Optional(http.HttpRequest))
		local is_valid = pcall(function()
			parsed_request = http.parse_request_head(served_connection.received_text, header_end_position)
		end)
		served_connection.received_text = ""
		local request = parsed_request
		if not is_valid or not request then return send_error(served_connection, 400, "Invalid request.") end
		if not is_allowed_host(request.headers.host or "", options.allowed_host_names) then return send_error(served_connection, 421, "Unknown host name.") end
		served_connection.served_connection_state = "waiting for response"
		record_progress(served_connection, WRITE_TIMEOUT_MS)
		local is_answered = false
		local operation = options.http_request_handler.handle_http_request(request, function(response)
			is_answered = true
			served_connection.response_operation = nil
			if served_connection.served_connection_state == "waiting for response" then return start_response(served_connection, response) end
			if response.response_body_stream then response.response_body_stream.close_chunk_stream() end
		end)
		if not is_answered then served_connection.response_operation = operation end
	end

	local function write_unsent_text(served_connection)
		--: is(served_connection, ServedConnection)
		--: returns()
		local unsent_text, sent_byte_count = served_connection.unsent_text, served_connection.sent_byte_count
		if unsent_text == "" then return end
		while sent_byte_count < #unsent_text do
			local written_byte_count = served_connection.client_connection:write(unsent_text:sub(sent_byte_count + 1, sent_byte_count + MAX_TRANSFER_BYTES))
			if not written_byte_count then return close_connection(served_connection, true) end
			if written_byte_count == 0 then break end
			sent_byte_count = sent_byte_count + written_byte_count
		end
		if sent_byte_count > served_connection.sent_byte_count then record_progress(served_connection, WRITE_TIMEOUT_MS) end
		served_connection.sent_byte_count = sent_byte_count
		if sent_byte_count < #unsent_text then return end
		served_connection.unsent_text = ""
		send_next_chunk(served_connection)
	end

	on_connection_ready = function(served_connection)
		if served_connection.served_connection_state == "sending response" then write_unsent_text(served_connection) end
		if served_connection.served_connection_state == "closed" then return end
		local received_bytes = served_connection.client_connection:read(MAX_TRANSFER_BYTES)
		if not received_bytes then return close_connection(served_connection, served_connection.served_connection_state ~= "waiting for close") end
		if received_bytes == "" then return end
		if served_connection.served_connection_state ~= "receiving request" then
			served_connection.discarded_byte_count = served_connection.discarded_byte_count + #received_bytes
			if served_connection.discarded_byte_count > MAX_DISCARDED_BYTES and served_connection.served_connection_state ~= "waiting for close" then close_connection(served_connection, true) end
			return
		end
		-- The end of the head can be split between two reads.
		local search_start = math.max(1, #served_connection.received_text - 2)
		served_connection.received_text = served_connection.received_text .. received_bytes
		local header_end_position = served_connection.received_text:find("\r\n\r\n", search_start, true)
		if header_end_position then return handle_request_head(served_connection, header_end_position) end
		if #served_connection.received_text > http.MAX_REQUEST_BYTES then
			served_connection.received_text = ""
			send_error(served_connection, 400, "The request is too long.")
		end
	end

	local function serve_connection(connection)
		--: is(connection, Connection)
		if #served_connections >= MAX_CONNECTIONS then
			local stalest_connection = nil --: is(stalest_connection, Optional(ServedConnection))
			for _, served_connection in ipairs(served_connections) do
				local waits_for_client = served_connection.served_connection_state ~= "waiting for response" and (served_connection.served_connection_state ~= "sending response" or served_connection.unsent_text ~= "")
				if waits_for_client and (not stalest_connection or served_connection.last_progress_at_ms < stalest_connection.last_progress_at_ms) then stalest_connection = served_connection end
			end
			if not stalest_connection then return connection:drop() end
			close_connection(stalest_connection, true)
		end
		local served_connection = { client_connection = connection, served_connection_state = "receiving request", last_progress_at_ms = 0, connection_deadline_ms = 0, received_text = "", discarded_byte_count = 0, unsent_text = "", sent_byte_count = 0,
			unread_body_stream = nil, is_body_chunked = false, response_operation = nil } --: is(served_connection, ServedConnection)
		served_connections[#served_connections + 1] = served_connection
		record_progress(served_connection, REQUEST_TIMEOUT_MS)
		update_watch(served_connection)
	end

	local listeners, listening_port = {}, options.requested_port --: is(listeners, List(Listener))
	for _, listen_address in ipairs(options.public_listen_addresses) do
		local listener, error_message = options.listen_for_connections(listening_port, serve_connection, listen_address)
		if not listener then
			for _, other_listener in ipairs(listeners) do other_listener:close() end
			return nil, error_message or "Can't listen on " .. listen_address
		end
		listeners[#listeners + 1] = listener
		if listener.port > 0 then listening_port = listener.port end
	end
	return { listening_port = listening_port, close_http_server = function()
		for _, listener in ipairs(listeners) do listener:close() end
		for index = #served_connections, 1, -1 do
			local served_connection = served_connections[index]
			if served_connection then close_connection(served_connection, true) end
		end
	end }
end

return M
