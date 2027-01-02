-- What answers the HTTP requests that web.public_http_server receives.
--: local compressed_streams = require("files.decompressed_random_access")
--: local http = require("web.http")
--: local results = require("results")

--: local ChunkStream = compressed_streams.ChunkStream
-- response_headers: Without Content-Length, Transfer-Encoding and Connection.
-- response_content_length: nil if it's unknown.
-- response_body_stream: nil if the response has no body, as for a HEAD request. The server closes it when it doesn't need it any more, also
--   after its end.
--: StreamedHttpResponse = { response_status = Number, response_headers = List(http.HttpHeader), response_content_length = Optional(Number), response_body_stream = Optional(ChunkStream) }
--: is_data_type(StreamedHttpResponse)

-- handle_http_request(request, on_http_response): Calls back later and once. The request comes without its body. After the operation was
--   canceled, the callback may not be called any more, and a response that still comes isn't used.
local HttpRequestHandler = {} --: is_interface(HttpRequestHandler)
function HttpRequestHandler.handle_http_request(http_request, on_http_response)
	--: is(http_request, http.HttpRequest); is(on_http_response, Function({ StreamedHttpResponse }, {}))
	--: returns(results.Operation)
end

return { HttpRequestHandler = HttpRequestHandler }
