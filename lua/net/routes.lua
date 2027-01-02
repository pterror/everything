-- Calls operations that are HTTP requests. The descriptions of OpenAPI, Google's discovery documents and Smithy are all read into routes,
-- which say where each argument goes in the request and what the responses are.
local http = require("net.http")
local results = require("results")
local json = require("web.json")
local schema = require("net.json_schema")
local services = require("net.service")
local streams = require("net.streams")
local types = require("net.service_types")
local xml = require("net.xml")
local xml_values = require("net.xml_values")
local percent_encoding = require("web.percent_encoding")

local M = {}

--: local Json = json.Json
-- argument_name: The argument of the operation. parameter_name: Its name in the request.
-- discriminator "headers": A record whose fields become headers. parameter_name is the prefix of their names.
-- style, is_exploded: As in OpenAPI 3.1, section 4.8.12.4. media_type: How the value is written, if not by a style.
--: ParameterLocation = { argument_name = String, parameter_name = String, discriminator = OneOf("path", "query", "header", "cookie", "headers"), style = String, is_exploded = Boolean, media_type = Optional(String) }
--: XmlName = { name = String, space = String }
-- argument_name: The argument that is the body. nil: The body is a record of all arguments without a location.
-- encode_body(value): Writes the body, if no encoder for the media type is suitable.
--: RequestBody = { argument_name = Optional(String), media_type = String, data_type = types.DataType, xml_name = Optional(XmlName), encode_body = Optional(Function({ Json }, { String })) }
--: is_data_type(RequestBody)
-- status: Such as "200", "2XX" or "default".
-- body_field_name, header_locations: If the result is more than the body, the field that gets the body, and the fields that get headers.
-- wrapper_element_name: The XML element that contains the result, if it isn't the root element.
--: ResponseDescription = { status = String, media_type = String, data_type = types.DataType, body_field_name = Optional(String), header_locations = List(ParameterLocation), wrapper_element_name = Optional(String) }
-- path_template: "{name}" stands for a parameter, "{name+}" for one in which "/" isn't escaped.
-- security_requirements: Alternatives, each of which is a list of the names of the security schemes that it needs.
--: Route = { method = String, path_template = String, parameter_locations = List(ParameterLocation), request_body = Optional(RequestBody), response_descriptions = List(ResponseDescription), security_requirements = List(List(String)), headers = List(http.HeaderField), pagination = Optional(Pagination) }
-- The value at response_field_path becomes the argument request_argument_name of the next request. A "." in the path leads into a record.
--: Pagination = { request_argument_name = String, response_field_path = String }
--: Routes = Map(String, Route)
--: SignRequest = Function({ http.ClientRequest, List(List(String)) }, { Optional(http.ClientRequest), Optional(String) })
--: HttpServiceOptions = { base_path = String, sign_request = Optional(SignRequest), headers = List(http.HeaderField), outcome_from_error_response = Optional(Function({ http.ResponseHead, String }, { Optional(services.CallOutcome) })), idle_timeout_ms = Optional(Number) }
--: is_data_type(HttpServiceOptions)
--: HttpServiceDependencies = { now_ms = Function({}, { Number }), now_unix_seconds = Function({}, { Number }), schedule = Function({ Function({}, {}), Optional(Number) }, {}), decoder = Function({}, { http.ContentDecoder }) }
--: is_data_type(HttpServiceDependencies)
--: extends(HttpServiceDependencies, http.HttpClientDependencies)

-- Maximum size of a response that is kept in memory. Doesn't apply if on_partial_result receives the parts.
local MAX_RESPONSE_BYTES = 256 * 1024 * 1024
-- Characters that stay unescaped in a "{name+}" parameter. RFC 3986 also allows "!$&'()*+,;=:@" in a path, but not every server decodes
-- them correctly.
local UNRESERVED_IN_PATH = "/"

local text_from_value, list_sorted_names = xml_values.text_from_value, schema.list_sorted_names

local function is_json(media_type)
	--: is(media_type, String)
	--: returns(Boolean)
	return media_type:find("^application/json") ~= nil or media_type:find("[+/]json$") ~= nil or media_type:find("[+/]json;") ~= nil
end
local function is_xml(media_type)
	--: is(media_type, String)
	--: returns(Boolean)
	return media_type:find("[+/]xml$") ~= nil or media_type:find("[+/]xml;") ~= nil
end
local function is_streaming_media_type(media_type)
	--: is(media_type, String)
	--: returns(Boolean)
	return media_type:find("^text/event%-stream") ~= nil or media_type:find("ndjson") ~= nil or media_type:find("jsonl") ~= nil or media_type:find("json%-seq") ~= nil or media_type:find("stream%+json") ~= nil
end
M.is_streaming_media_type = is_streaming_media_type

-- Returns the escaped names and values of a parameter in its style. There are several only for styles such as "form". Only query parameters
-- and cookies use the names: In a path and in a header, the value is everything.
local function serialize_parameter(location, value)
	--: is(location, ParameterLocation)
	--: is(value, Json)
	--: returns(List(http.HeaderField))
	local function encode_text(text)
		--: is(text, String)
		--: returns(String)
		return location.discriminator == "header" and text or http.percent_encode(text)
	end
	local style, name = location.style, http.percent_encode(location.parameter_name, "[]$")
	local media_type = location.media_type
	if media_type then
		local encoded_text = is_json(media_type) and json.serialize(value) or text_from_value(value)
		return { { name, encode_text(encoded_text) } }
	end
	local items, fields = schema.items_from_json(value), schema.fields_from_json(value)
	local separator = ","
	if style == "spaceDelimited" then separator = "%20" elseif style == "pipeDelimited" then separator = "%7C" elseif style == "tabDelimited" then separator = "%09" end
	local encoded_pairs = {}
	--: is(encoded_pairs, List(http.HeaderField))
	local is_form = style == "form" or separator ~= "," or style == "deepObject"
	if items then
		local parts = {}
		--: is(parts, List(String))
		for _, item in ipairs(items) do
			parts[#parts + 1] = encode_text(text_from_value(item))
			encoded_pairs[#encoded_pairs + 1] = { name, encode_text(text_from_value(item)) }
		end
		if is_form and location.is_exploded or style == "deepObject" then return encoded_pairs end
		if style == "label" then return { { "", "." .. table.concat(parts, location.is_exploded and "." or ",") } } end
		if style == "matrix" then
			if location.is_exploded then
				for i, part in ipairs(parts) do parts[i] = ";" .. name .. "=" .. part end
				return { { "", table.concat(parts) } }
			end
			return { { "", ";" .. name .. "=" .. table.concat(parts, ",") } }
		end
		return { { name, table.concat(parts, separator) } }
	elseif fields then
		local parts, joined_pairs = {}, {}
		--: is(parts, List(String)); is(joined_pairs, List(String))
		local function add_nested_pairs(key_prefix, nested_value)
			--: is(key_prefix, String)
			--: is(nested_value, Json)
			--: returns()
			local nested_fields, nested_items = schema.fields_from_json(nested_value), schema.items_from_json(nested_value)
			if nested_fields then for _, key in ipairs(list_sorted_names(nested_fields)) do add_nested_pairs(key_prefix .. "[" .. http.percent_encode(key) .. "]", nested_fields[key] or false) end
			elseif nested_items then for _, item in ipairs(nested_items) do encoded_pairs[#encoded_pairs + 1] = { key_prefix, encode_text(text_from_value(item)) } end
			else encoded_pairs[#encoded_pairs + 1] = { key_prefix, encode_text(text_from_value(nested_value)) } end
		end
		if style == "deepObject" then
			add_nested_pairs(name, value)
			return encoded_pairs
		end
		for _, key in ipairs(list_sorted_names(fields)) do
			local encoded_value = encode_text(text_from_value(fields[key] or false))
			parts[#parts + 1] = encode_text(key) parts[#parts + 1] = encoded_value
			joined_pairs[#joined_pairs + 1] = encode_text(key) .. "=" .. encoded_value
			encoded_pairs[#encoded_pairs + 1] = { http.percent_encode(key, "[]$"), encoded_value }
		end
		if is_form and location.is_exploded then return encoded_pairs end
		if style == "label" then return { { "", "." .. (location.is_exploded and table.concat(joined_pairs, ".") or table.concat(parts, ",")) } } end
		if style == "matrix" then return { { "", location.is_exploded and ";" .. table.concat(joined_pairs, ";") or ";" .. name .. "=" .. table.concat(parts, ",") } } end
		return { { name, location.is_exploded and table.concat(joined_pairs, ",") or table.concat(parts, separator) } }
	end
	local encoded_text = encode_text(text_from_value(value))
	if style == "label" then encoded_text = "." .. encoded_text elseif style == "matrix" then encoded_text = ";" .. name .. "=" .. encoded_text end
	return { { name, encoded_text } }
end

-- The boundary has to be a text that appears in none of the parts.
local function serialize_multipart_form(value, form_type, named_types)
	--: is(value, Json)
	--: is(form_type, Optional(types.RecordDataType))
	--: is(named_types, types.NamedTypes)
	--: returns(String, String)
	local parts = {}
	--: is(parts, List(String))
	local fields = schema.fields_from_json(value) or error("a form is a record", 0)
	for _, name in ipairs(list_sorted_names(fields)) do
		local field = form_type and types.find_field(form_type, name)
		local field_type = field and types.flatten_type(field.data_type, named_types) or types.create_any_type("")
		local list_type = types.as_list(field_type)
		local item = fields[name]
		if item == nil then continue end
		local is_file = field_type.discriminator == "bytes"
		if list_type then is_file = types.flatten_type(list_type.element_type, named_types).discriminator == "bytes" end
		for _, part_value in ipairs(list_type and schema.items_from_json(item) or { item }) do
			local quoted_name = name:gsub('["\r\n]', "_")
			local part_head = 'Content-Disposition: form-data; name="' .. quoted_name .. '"'
			if is_file then part_head = part_head .. '; filename="' .. quoted_name .. '"\r\nContent-Type: application/octet-stream'
			elseif type(part_value) == "table" then part_head = part_head .. "\r\nContent-Type: application/json" end
			parts[#parts + 1] = part_head .. "\r\n\r\n" .. text_from_value(part_value)
		end
	end
	local joined_parts = table.concat(parts)
	local boundary, count = "part", 0
	while joined_parts:find(boundary .. count, 1, true) do count = count + 1 end
	boundary = boundary .. count
	return "--" .. boundary .. "\r\n" .. table.concat(parts, "\r\n--" .. boundary .. "\r\n") .. "\r\n--" .. boundary .. "--\r\n", boundary
end

function M.create_request(route, arguments, named_types, base_path)
	--: is(route, Route)
	--: is(arguments, services.Arguments)
	--: is(named_types, types.NamedTypes)
	--: is(base_path, String)
	--: returns(http.ClientRequest)
	local path, query, headers, cookies, located_arguments = route.path_template, {}, {}, {}, {}
	--: is(query, List(String)); is(headers, List(http.HeaderField)); is(cookies, List(String)); is(located_arguments, Set(String))
	for _, header in ipairs(route.headers) do headers[#headers + 1] = header end
	for _, location in ipairs(route.parameter_locations) do
		located_arguments[location.argument_name] = true
		local value = arguments[location.argument_name]
		if value == nil then
			if location.discriminator == "path" then error(location.argument_name .. " is missing", 0) end
			continue
		end
		if location.discriminator == "headers" then
			local fields = schema.fields_from_json(value) or arguments
			for _, name in ipairs(list_sorted_names(fields)) do headers[#headers + 1] = { location.parameter_name .. name, text_from_value(fields[name] or "") } end
			continue
		end
		local encoded_pairs = serialize_parameter(location, value)
		if location.discriminator == "path" then
			local first_pair = encoded_pairs[1]
			local text = first_pair and first_pair[2] or ""
			-- With an empty parameter, the path would be a different one.
			if text == "" then error(location.argument_name .. " is empty", 0) end
			local placeholder = "{" .. location.parameter_name .. "}"
			local position = path:find(placeholder, 1, true)
			if not position then
				placeholder = "{" .. location.parameter_name .. "+}"
				position = path:find(placeholder, 1, true)
				text = http.percent_encode(text_from_value(value), UNRESERVED_IN_PATH)
			end
			-- As a complete path segment, "." and ".." would change the path.
			if text == "." or text == ".." then text = text:gsub("%.", "%%2E") end
			while position do
				path = path:sub(1, position - 1) .. text .. path:sub(position + #placeholder)
				position = path:find(placeholder, position + #text, true)
			end
		elseif location.discriminator == "query" then
			for _, pair in ipairs(encoded_pairs) do query[#query + 1] = pair[1] .. "=" .. pair[2] end
		elseif location.discriminator == "header" then
			for _, pair in ipairs(encoded_pairs) do headers[#headers + 1] = { location.parameter_name, pair[2] } end
		else
			for _, pair in ipairs(encoded_pairs) do cookies[#cookies + 1] = pair[1] .. "=" .. pair[2] end
		end
	end
	if #cookies > 0 then headers[#headers + 1] = { "Cookie", table.concat(cookies, "; ") } end
	local body_text, request_body = "", route.request_body
	if request_body then
		local value = nil
		--: is(value, Optional(Json))
		if request_body.argument_name then value = arguments[request_body.argument_name]
		else
			local remaining_arguments = {}
			--: is(remaining_arguments, services.Arguments)
			for name, argument in pairs(arguments) do
				if not located_arguments[name] then remaining_arguments[name] = argument end
			end
			value = { discriminator = "object", fields = remaining_arguments }
		end
		if value ~= nil then
			local media_type, body_type = request_body.media_type, types.flatten_type(request_body.data_type, named_types)
			local encode_body = request_body.encode_body
			if encode_body then body_text = encode_body(value)
			elseif is_json(media_type) then body_text = json.serialize(value)
			elseif media_type:find("^application/x%-www%-form%-urlencoded") then
				local parts = {}
				--: is(parts, List(String))
				local location = { argument_name = "", parameter_name = "", discriminator = "query", style = "form", is_exploded = true, media_type = nil }
				--: is(location, ParameterLocation)
				local fields = schema.fields_from_json(value) or error("a form is a record", 0)
				for _, name in ipairs(list_sorted_names(fields)) do
					location.parameter_name = name
					location.style = schema.fields_from_json(fields[name]) and "deepObject" or "form"
					for _, pair in ipairs(serialize_parameter(location, fields[name] or false)) do parts[#parts + 1] = pair[1] .. "=" .. pair[2] end
				end
				body_text = table.concat(parts, "&")
			elseif media_type:find("^multipart/") then
				local boundary
				body_text, boundary = serialize_multipart_form(value, types.as_record(body_type), named_types)
				media_type = "multipart/form-data; boundary=" .. boundary
			elseif is_xml(media_type) then
				local xml_name = request_body.xml_name or { name = request_body.data_type.discriminator == "named" and request_body.data_type.name or "root", space = "" }
				body_text = type(value) == "string" and body_type.discriminator ~= "record" and value or xml.serialize(xml_values.element_from_value(value, request_body.data_type, named_types, xml_name.name, xml_name.space))
			else body_text = text_from_value(value) end
			local has_content_type = false
			for _, header in ipairs(headers) do if header[1]:lower() == "content-type" then has_content_type = true end end
			if not has_content_type then headers[#headers + 1] = { "Content-Type", media_type } end
		end
	end
	-- The fragment is never sent (RFC 9110, section 4.2.5). Some descriptions use it to distinguish operations with the same path.
	local target = base_path .. path:gsub("#.*", "")
	if target:sub(1, 1) ~= "/" then target = "/" .. target end
	if #query > 0 then target = target .. (target:find("?", 1, true) and "&" or "?") .. table.concat(query, "&") end
	return { method = route.method, target = target, headers = headers, body = body_text }
end

local function find_response_description(route, status, media_type)
	--: is(route, Route)
	--: is(status, Number)
	--: is(media_type, String)
	--: returns(Optional(ResponseDescription))
	local essence = media_type:match("^[^;%s]*") or media_type
	local best_match, best_score = nil, 0
	--: is(best_match, Optional(ResponseDescription))
	for _, description in ipairs(route.response_descriptions) do
		local score = description.status == ("%d"):format(status) and 8 or description.status:upper() == ("%dXX"):format(math.floor(status / 100)) and 4 or description.status == "default" and 2 or 0
		if score > 0 and description.media_type:lower():match("^[^;%s]*") == essence:lower() then score = score + 1 end
		if score > best_score then best_match, best_score = description, score end
	end
	return best_match
end

-- Returns the value of the body and its deviations from the description.
local function parse_response_body(text, media_type, response_description, named_types)
	--: is(text, String)
	--: is(media_type, String)
	--: is(response_description, Optional(ResponseDescription))
	--: is(named_types, types.NamedTypes)
	--: returns(Json, List(String))
	local deviations = {}
	--: is(deviations, List(String))
	local data_type = response_description and response_description.data_type or types.create_any_type("the description has no such answer")
	local null_value = { discriminator = "null" }
	--: is(null_value, Json)
	-- A body of type "bytes" isn't parsed, whatever its media type is. A file that is transferred can be JSON, too.
	if types.flatten_type(data_type, named_types).discriminator == "bytes" then return text, deviations end
	if text == "" then return null_value, deviations end
	if not response_description then deviations[#deviations + 1] = "the description has no such answer" end
	local result = text
	--: is(result, Json)
	if is_json(media_type) then
		local value, error_message = json.parse(text, 256)
		if value == nil then return text, { "not JSON, though it says so: " .. (error_message or "") } end
		result = value
	elseif is_xml(media_type) then
		local element, error_message = xml.parse(text)
		if not element then return text, { "not XML, though it says so: " .. (error_message or "") } end
		local wrapper_element_name = response_description and response_description.wrapper_element_name
		result = xml_values.value_from_element(wrapper_element_name and xml.find_child_element(element, wrapper_element_name) or element, data_type, named_types)
	elseif media_type:find("^application/x%-www%-form%-urlencoded") then
		local fields = {}
		--: is(fields, services.Arguments)
		for key, value in text:gmatch("([^&=]+)=?([^&]*)") do fields[percent_encoding.decode((key:gsub("+", " ")))] = percent_encoding.decode((value:gsub("+", " "))) end
		result = { discriminator = "object", fields = fields }
	end
	if response_description then
		for _, problem in ipairs(types.validate_value(result, data_type, named_types)) do deviations[#deviations + 1] = problem end
	end
	return result, deviations
end

-- Returns the item as JSON, or as a text if it isn't JSON.
local function json_or_text_from_line(text)
	--: is(text, String)
	--: returns(Json)
	local value = json.parse(text, 256)
	if value == nil then return text end
	return value
end

-- Returns a function that takes the bytes of a streamed body and calls emit(value, event_name, event_id) for each complete item.
--: StreamItemCallback = Function({ Json, Optional(String), Optional(String) }, {})
function M.create_stream_item_reader(media_type, on_item)
	--: is(media_type, String)
	--: is(on_item, StreamItemCallback)
	--: returns(Function({ String }, {}))
	local unread_text = ""
	if not media_type:find("^text/event%-stream") then
		return function(data)
			--: is(data, String)
			unread_text = unread_text .. data
			while true do
				local line, next_position = unread_text:match("^\30?([^\n]*)\n()")
				if not line or not next_position then return end
				unread_text = unread_text:sub(next_position)
				if line:find("%S") then on_item(json_or_text_from_line(line)) end
			end
		end
	end
	-- The HTML Standard, section 9.2.6.
	local lines, name, id = {}, nil, nil
	--: is(lines, List(String)); is(name, Optional(String)); is(id, Optional(String))
	return function(data)
		--: is(data, String)
		unread_text = unread_text .. data
		while true do
			local line, next_position = unread_text:match("^([^\r\n]*)\r?\n()")
			if not line or not next_position then return end
			unread_text = unread_text:sub(next_position)
			if line == "" then
				if #lines > 0 then on_item(json_or_text_from_line(table.concat(lines, "\n")), name, id) end
				lines, name = {}, nil
			else
				local field, value = line:match("^([^:]*):? ?(.*)$")
				if field == "data" then lines[#lines + 1] = value or "" elseif field == "event" then name = value elseif field == "id" then id = value end
			end
		end
	end
end

-- Returns the arguments with the query parameters of target applied to them, such as those of a link to the next page, "/items?page=2".
local function arguments_from_link_target(target, route, previous_arguments)
	--: is(target, String)
	--: is(route, Route)
	--: is(previous_arguments, services.Arguments)
	--: returns(services.Arguments)
	local result = {}
	--: is(result, services.Arguments)
	for name, value in pairs(previous_arguments) do result[name] = value end
	for key, value in (target:match("%?([^#]*)") or ""):gmatch("([^&=]+)=?([^&]*)") do
		key, value = percent_encoding.decode(key), percent_encoding.decode((value:gsub("+", " ")))
		for _, location in ipairs(route.parameter_locations) do
			if location.discriminator == "query" and location.parameter_name == key and schema.items_from_json(result[location.argument_name]) == nil then
				result[location.argument_name] = type(previous_arguments[location.argument_name]) == "number" and tonumber(value) or tonumber(value) and previous_arguments[location.argument_name] == nil and tonumber(value) or value
			end
		end
	end
	return result
end

function M.connect(dependencies, connector, service_description, routes_by_operation, options)
	--: is(dependencies, HttpServiceDependencies)
	--: is(connector, streams.Connector)
	--: is(service_description, services.Service)
	--: is(routes_by_operation, Routes)
	--: is(options, HttpServiceOptions)
	--: returns(services.Connection)
	local named_types = service_description.named_types

	local function call(name, arguments, handlers)
		--: is(name, String)
		--: is(arguments, services.Arguments)
		--: is(handlers, services.CallHandlers)
		--: returns(results.Operation)
		local has_ended, was_sent = false, false
		local stop_request = nil
		--: is(stop_request, Optional(Function({}, { Boolean })))
		local function finish(outcome)
			--: is(outcome, services.CallOutcome)
			--: returns()
			if has_ended then return end
			has_ended = true
			handlers.on_ended(outcome)
		end
		local call_operation = { cancel = function()
			if has_ended then return end
			if stop_request then was_sent = stop_request() end
			finish({ discriminator = "stopped", was_sent = was_sent })
		end }
		--: is(call_operation, results.Operation)
		-- Reports the outcome only after call() has returned.
		local function finish_later(outcome)
			--: is(outcome, services.CallOutcome)
			--: returns(results.Operation)
			dependencies.schedule(function() finish(outcome) end, dependencies.now_ms())
			return call_operation
		end
		local route = routes_by_operation[name]
		local problems = services.check_arguments(service_description, name, arguments)
		if problems or not route then return finish_later({ discriminator = "wrong", problems = problems or { "there is no " .. name } }) end
		local is_valid, request_or_error = pcall(function() return M.create_request(route, arguments, named_types, options.base_path) end)
		if not is_valid then return finish_later({ discriminator = "wrong", problems = { request_or_error } }) end
		local request = request_or_error
		request.idle_timeout_ms = options.idle_timeout_ms
		for _, header in ipairs(options.headers) do request.headers[#request.headers + 1] = header end
		local has_accept = false
		for _, header in ipairs(request.headers) do if header[1]:lower() == "accept" then has_accept = true end end
		if not has_accept then
			local accepted_media_types, is_accepted = {}, {}
			--: is(accepted_media_types, List(String)); is(is_accepted, Set(String))
			for _, response_description in ipairs(route.response_descriptions) do
				if response_description.media_type ~= "" and not is_accepted[response_description.media_type] then accepted_media_types[#accepted_media_types + 1] = response_description.media_type is_accepted[response_description.media_type] = true end
			end
			local accept = { "Accept", #accepted_media_types > 0 and table.concat(accepted_media_types, ", ") or "*/*" }
			--: is(accept, http.HeaderField)
			request.headers[#request.headers + 1] = accept
		end
		if options.sign_request then
			local signed_request, error_message = options.sign_request(request, route.security_requirements)
			if not signed_request then return finish_later({ discriminator = "wrong", problems = { error_message or "it can't be signed" } }) end
			request = signed_request
		end
		local response_head, body_parts, received_bytes, read_stream_items, collected_items = nil, {}, 0, nil, {}
		--: is(response_head, Optional(http.ResponseHead)); is(body_parts, List(String)); is(read_stream_items, Optional(Function({ String }, {}))); is(collected_items, List(Json))
		local is_success, is_binary, media_type, on_partial_result = false, false, "", handlers.on_partial_result
		stop_request = http.send_request(dependencies, connector, request, {
			on_upload_progress = function(sent_bytes, total_bytes) if handlers.on_progress then handlers.on_progress(sent_bytes, total_bytes) end end,
			on_head = function(new_head)
				response_head = new_head
				is_success = new_head.status >= 200 and new_head.status < 300
				media_type = new_head.headers["content-type"] or ""
				local response_description = find_response_description(route, new_head.status, media_type)
				is_binary = response_description ~= nil and types.flatten_type(response_description.data_type, named_types).discriminator == "bytes"
				if is_success and is_streaming_media_type(media_type) and not is_binary then
					read_stream_items = M.create_stream_item_reader(media_type, function(value)
						if on_partial_result then on_partial_result(value) else collected_items[#collected_items + 1] = value end
					end)
				end
			end,
			on_body_bytes = function(bytes)
				if has_ended then return end
				received_bytes = received_bytes + #bytes
				if is_success and handlers.on_progress then handlers.on_progress(received_bytes, tonumber((response_head and response_head.headers["content-length"]) or "")) end
				if read_stream_items then return read_stream_items(bytes) end
				local is_opaque = is_binary or not is_json(media_type) and not is_xml(media_type)
				if is_success and is_opaque and on_partial_result then return on_partial_result(bytes) end
				if received_bytes > MAX_RESPONSE_BYTES then
					if stop_request then stop_request() end
					return finish({ discriminator = "broken", error_message = "an answer larger than " .. MAX_RESPONSE_BYTES .. " bytes" })
				end
				body_parts[#body_parts + 1] = bytes
			end,
			on_ended = function(ending)
				if has_ended then return end
				if ending.discriminator == "unreachable" then return finish({ discriminator = "not now", error_message = ending.error_message }) end
				if ending.discriminator == "invalid" then return finish({ discriminator = "broken", error_message = ending.error_message }) end
				local final_head = response_head
				if ending.discriminator == "interrupted" or not final_head then return finish({ discriminator = "unclear", error_message = ending.error_message }) end
				local status, headers = final_head.status, final_head.headers
				if read_stream_items then return finish({ discriminator = "answer", value = { discriminator = "list", items = collected_items }, deviations = {} }) end
				local response_description = find_response_description(route, status, media_type)
				local value, deviations = parse_response_body(table.concat(body_parts), media_type, response_description, named_types)
				if is_success then
					-- The result consists of more than the body.
					if response_description and (response_description.body_field_name or #response_description.header_locations > 0) then
						local result_fields = {}
						--: is(result_fields, services.Arguments)
						-- If the body is only one of the fields, the types of the other fields are those of the operation's result.
						local operation = services.find_operation(service_description, name)
						local result_type = types.as_record(types.flatten_type(response_description.data_type, named_types)) or operation and types.as_record(types.flatten_type(operation.result_data_type, named_types))
						if response_description.body_field_name then result_fields[response_description.body_field_name] = value else for key, field_value in pairs(schema.fields_from_json(value) or {}) do result_fields[key] = field_value end end
						for _, location in ipairs(response_description.header_locations) do
							local header_value = headers[location.parameter_name:lower()]
							if location.discriminator == "headers" then
								local matching_headers = {}
								--: is(matching_headers, services.Arguments)
								for key, response_header_value in pairs(headers) do
									if key:sub(1, #location.parameter_name) == location.parameter_name:lower() then matching_headers[key:sub(#location.parameter_name + 1)] = response_header_value end
								end
								result_fields[location.argument_name] = { discriminator = "object", fields = matching_headers }
							elseif header_value then
								local field = result_type and types.find_field(result_type, location.argument_name)
								result_fields[location.argument_name] = field and xml_values.value_from_text(header_value, types.flatten_type(field.data_type, named_types)) or header_value
							end
						end
						local result = { discriminator = "object", fields = result_fields }
						--: is(result, Json)
						value = result
					end
					local next_target, pagination = http.parse_link_header(headers.link or "").next, route.pagination
					if pagination then
						local token = value
						--: is(token, Optional(Json))
						for field_name in pagination.response_field_path:gmatch("[^%.]+") do
							--: is(field_name, String)
							token = (schema.fields_from_json(token) or {})[field_name]
						end
						local has_next_page = token ~= nil and token ~= "" and (type(token) ~= "table" or token.discriminator ~= "null")
						if has_next_page and token ~= nil then
							local next_arguments = {}
							--: is(next_arguments, services.Arguments)
							for key, argument in pairs(arguments) do next_arguments[key] = argument end
							next_arguments[pagination.request_argument_name] = token
							return finish({ discriminator = "answer", value = value, deviations = deviations, next_arguments = next_arguments })
						end
					end
					return finish({ discriminator = "answer", value = value, deviations = deviations, next_arguments = next_target and arguments_from_link_target(next_target, route, arguments) or nil })
				end
				if status == 429 or status == 503 or status == 408 or status == 425 then
					return finish({ discriminator = "not now", error_message = status .. " " .. final_head.reason, retry_after_ms = http.retry_after_ms_from_headers(headers, dependencies.now_unix_seconds()) })
				end
				if options.outcome_from_error_response then
					local specific_outcome = options.outcome_from_error_response(final_head, table.concat(body_parts))
					if specific_outcome then return finish(specific_outcome) end
				end
				-- These come from a gateway that got no response from the service.
				if status == 502 or status == 504 then return finish({ discriminator = "unclear", error_message = status .. " " .. final_head.reason }) end
				local reason = final_head.reason
				local error_fields = schema.fields_from_json(value)
				for _, key in ipairs({ "message", "detail", "title", "error_description", "error" }) do
					local text = error_fields and schema.text_from_json(error_fields[key])
					if text then reason = text break end
				end
				if headers.location then reason = reason .. " (it's at " .. headers.location .. ")" end
				finish({ discriminator = "refused", code = tostring(status), error_message = reason, value = value })
			end,
		})
		return call_operation
	end
	return { service_description = service_description, call = call }
end

return M
