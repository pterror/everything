-- Reads and polls news feeds: Atom (RFC 4287, with its own schema), RSS (with the handwritten schema data/net/rss.added.rnc) and JSON Feed.
-- The value of a feed keeps the structure and the names of its format.
local results = require("results")
local json = require("web.json")
local http = require("net.http")
local rnc = require("net.rnc")
local routes = require("net.routes")
local schema = require("net.json_schema")
local services = require("net.service")
local streams = require("net.streams")
local types = require("net.service_types")
local xml = require("net.xml")
local xml_values = require("net.xml_values")

local M = {}

--: local Json = json.Json
--: local Fields = schema.Fields
--: local Type = types.DataType
--: FeedFormats = { document_elements = List(rnc.RootElement), problems = List(String) }
--: FeedOptions = { headers = List(http.HeaderField), poll_interval_ms = Number }

local NO_NAMED_TYPES, NO_FIELDS = {}, {}
--: is(NO_NAMED_TYPES, types.NamedTypes); is(NO_FIELDS, Fields)
local ATOM_NAMESPACE = "http://www.w3.org/2005/Atom"
local MS_PER_MINUTE = 60 * 1000
-- After this many failures in a row, the interval stops growing.
local MAX_INTERVAL_DOUBLINGS = 6

-- JSON Feed 1.1 (https://www.jsonfeed.org/version/1.1/) has no official schema either.
local TEXT_TYPE, AUTHORS_TYPE = { discriminator = "text" }, nil
--: is(TEXT_TYPE, Type)
local function create_record_type(required, optional)
	--: is(required, Map(String, Type))
	--: is(optional, Map(String, Type))
	--: returns(Type)
	local fields = {}
	--: is(fields, List(types.Field))
	for name, data_type in pairs(required) do fields[#fields + 1] = { name = name, data_type = data_type, is_required = true } end
	for name, data_type in pairs(optional) do fields[#fields + 1] = { name = name, data_type = data_type, is_required = false } end
	table.sort(fields, function(a, b) return a.name < b.name end)
	return { discriminator = "record", fields = fields, additional_fields_type = types.create_any_type("extensions begin with _") }
end
local function create_list_type(element_type)
	--: is(element_type, Type)
	--: returns(Type)
	return { discriminator = "list", element_type = element_type }
end
local NUMBER_TYPE = { discriminator = "number", is_integer = false }
--: is(NUMBER_TYPE, Type)
AUTHORS_TYPE = create_list_type(create_record_type({}, { name = TEXT_TYPE, url = TEXT_TYPE, avatar = TEXT_TYPE }))
local JSON_FEED_TYPE = create_record_type({ version = TEXT_TYPE, title = TEXT_TYPE, items = create_list_type(create_record_type({ id = TEXT_TYPE }, { url = TEXT_TYPE, external_url = TEXT_TYPE, title = TEXT_TYPE, content_html = TEXT_TYPE, content_text = TEXT_TYPE, summary = TEXT_TYPE, image = TEXT_TYPE,
	banner_image = TEXT_TYPE, date_published = TEXT_TYPE, date_modified = TEXT_TYPE, authors = AUTHORS_TYPE, tags = create_list_type(TEXT_TYPE), language = TEXT_TYPE,
	attachments = create_list_type(create_record_type({ url = TEXT_TYPE, mime_type = TEXT_TYPE }, { title = TEXT_TYPE, size_in_bytes = NUMBER_TYPE, duration_in_seconds = NUMBER_TYPE })) })) },
	{ home_page_url = TEXT_TYPE, feed_url = TEXT_TYPE, description = TEXT_TYPE, user_comment = TEXT_TYPE, next_url = TEXT_TYPE, icon = TEXT_TYPE, favicon = TEXT_TYPE, authors = AUTHORS_TYPE, language = TEXT_TYPE, expired = { discriminator = "boolean" }, hubs = create_list_type(types.create_any_type("a hub")) })

-- schemas: The texts of schemas in the compact syntax of RELAX NG.
function M.formats_from_schemas(schemas)
	--: is(schemas, List(String))
	--: returns(FeedFormats)
	local document_elements, problems = {}, {}
	--: is(document_elements, List(rnc.RootElement)); is(problems, List(String))
	for _, schema_text in ipairs(schemas) do
		local schema_elements, schema_problems = rnc.parse_schema(schema_text)
		for _, document_element in ipairs(schema_elements) do document_elements[#document_elements + 1] = document_element end
		for _, problem in ipairs(schema_problems) do problems[#problems + 1] = problem end
	end
	return { document_elements = document_elements, problems = problems }
end

-- Replaces XHTML content with its source text, because reading it into fields would lose the order of text and elements.
local function flatten_xhtml(element)
	--: is(element, xml.XmlElement)
	--: returns()
	local is_xhtml = element.xml_namespace == ATOM_NAMESPACE and element.attributes.type == "xhtml"
	if is_xhtml then
		local parts = {}
		--: is(parts, List(String))
		for _, child in ipairs(xml.get_child_elements(element, nil, nil)) do parts[#parts + 1] = (xml.serialize(child):gsub("^<%?.-%?>", "")) end
		element.nodes = { { discriminator = "text", text = table.concat(parts) } }
		return
	end
	for _, child in ipairs(xml.get_child_elements(element, nil, nil)) do flatten_xhtml(child) end
end

-- Returns the name of the format, such as "Atom feed", "RSS rss" or "JSON feed", the value, and its deviations from the schema. If the text
-- isn't a feed, returns nil, nil and a list with the reason.
function M.parse_feed(formats, text)
	--: is(formats, FeedFormats)
	--: is(text, String)
	--: returns(Optional(String), Optional(Json), List(String))
	text = text:gsub("^\239\187\191", ""):gsub("^%s+", "")
	if text:sub(1, 1) == "{" then
		local value, error_message = json.parse(text)
		local fields = value ~= nil and schema.fields_from_json(value) or NO_FIELDS
		local version = fields.version
		if value == nil or type(version) ~= "string" or not version:find("jsonfeed.org", 1, true) then return nil, nil, { error_message or "it isn't a JSON Feed" } end
		return "JSON feed", value, types.validate_value(value, JSON_FEED_TYPE, NO_NAMED_TYPES)
	end
	local root, error_message = xml.parse(text)
	if not root then return nil, nil, { error_message or "" } end
	flatten_xhtml(root)
	for _, document_element in ipairs(formats.document_elements) do
		if document_element.name == root.name and document_element.xml_namespace == root.xml_namespace then
			local value = xml_values.value_from_element(root, document_element.type, NO_NAMED_TYPES)
			return (document_element.xml_namespace == ATOM_NAMESPACE and "Atom " or "RSS ") .. document_element.name, value, types.validate_value(value, document_element.type, NO_NAMED_TYPES)
		end
	end
	return nil, nil, { "it's " .. root.name .. ", no feed" }
end

-- The operation "read" returns { is, feed, etag, modified }. With the etag or modified of the previous result, it returns only { is =
-- "same" } if nothing has changed.
-- subscribe_to_events() polls the feed every poll_interval_ms, because a site can't report news by itself, and reports each change as the
-- event "feed". The feed's own "ttl" and the site's "Retry-After" lengthen the interval.
function M.connect(dependencies, connector, formats, path, options)
	--: is(dependencies, routes.HttpServiceDependencies)
	--: is(connector, streams.Connector)
	--: is(formats, FeedFormats)
	--: is(path, String)
	--: is(options, FeedOptions)
	--: returns(services.Connection)
	local ANY_TYPE = types.create_any_type("one of the formats")
	local BYTES_TYPE = { discriminator = "bytes" }
	--: is(BYTES_TYPE, Type)
	local argument_fields = { { name = "etag", data_type = TEXT_TYPE, is_required = false }, { name = "modified", data_type = TEXT_TYPE, is_required = false } }
	--: is(argument_fields, List(types.Field))
	local feed_types = {}
	--: is(feed_types, List(Type))
	for _, document_element in ipairs(formats.document_elements) do feed_types[#feed_types + 1] = document_element.type end
	feed_types[#feed_types + 1] = JSON_FEED_TYPE
	local result_type = create_record_type({ is = TEXT_TYPE }, { feed = { discriminator = "any_of", member_types = feed_types }, etag = TEXT_TYPE, modified = TEXT_TYPE, ttl = NUMBER_TYPE })
	-- A service with the one operation that reads a feed.
	local function create_feed_reading_service(service_name, result_data_type)
		--: is(service_name, String); is(result_data_type, Type)
		--: returns(services.Service)
		return { name = service_name, description = "", operations = { { name = "read", documentation = "", argument_data_type = { discriminator = "record", fields = argument_fields, additional_fields_type = nil }, result_data_type = result_data_type, effect = "read_only", has_partial_results = false, is_deprecated = false } }, named_types = {}, gaps = {} }
	end
	local service_description = create_feed_reading_service("feed", result_type)
	local http_service = create_feed_reading_service("", ANY_TYPE)
	local http_connection = routes.connect(dependencies, connector, http_service, { read = { method = "GET", path_template = path,
		parameter_locations = { { argument_name = "etag", parameter_name = "If-None-Match", discriminator = "header", style = "simple", is_exploded = false }, { argument_name = "modified", parameter_name = "If-Modified-Since", discriminator = "header", style = "simple", is_exploded = false } },
		response_descriptions = { { status = "2XX", media_type = "*/*", data_type = BYTES_TYPE, body_field_name = "body", header_locations = { { argument_name = "etag", parameter_name = "ETag", discriminator = "header", style = "simple", is_exploded = false }, { argument_name = "modified", parameter_name = "Last-Modified", discriminator = "header", style = "simple", is_exploded = false } } } },
		security_requirements = {}, headers = { { "Accept", "application/atom+xml, application/rss+xml, application/feed+json, application/xml;q=0.9, */*;q=0.5" } } } },
		{ base_path = "", headers = options.headers, outcome_from_error_response = function(response_head)
			if response_head.status ~= 304 then return nil end
			local not_modified = { is = "same" }
			--: is(not_modified, Fields)
			return { discriminator = "answer", value = { discriminator = "object", fields = not_modified }, deviations = {} }
		end })
	local function call(name, arguments, handlers)
		--: is(name, String)
		--: is(arguments, services.Arguments)
		--: is(handlers, services.CallHandlers)
		--: returns(results.Operation)
		return http_connection.call(name, arguments, { on_progress = handlers.on_progress, on_ended = function(outcome)
			if outcome.discriminator ~= "answer" then return handlers.on_ended(outcome) end
			local result_fields = schema.fields_from_json(outcome.value) or NO_FIELDS
			local body = result_fields.body
			if type(body) ~= "string" then return handlers.on_ended(outcome) end
			local format_name, value, deviations = M.parse_feed(formats, body)
			if not format_name or value == nil then return handlers.on_ended({ discriminator = "broken", error_message = deviations[1] or "" }) end
			local channel_fields = schema.fields_from_json((schema.fields_from_json(value) or NO_FIELDS).channel) or NO_FIELDS
			local fields = { is = format_name, feed = value, etag = result_fields.etag, modified = result_fields.modified, ttl = channel_fields.ttl }
			--: is(fields, Fields)
			handlers.on_ended({ discriminator = "answer", value = { discriminator = "object", fields = fields }, deviations = deviations })
		end })
	end
	return { service_description = service_description, call = call, subscribe_to_events = function(callback)
		local is_stopped, failure_count, last_validators, is_away = false, 0, {}, false
		--: is(last_validators, services.Arguments)
		local current_operation = nil
		--: is(current_operation, Optional(results.Operation))
		local function poll()
			if is_stopped then return end
			current_operation = call("read", last_validators, { on_ended = function(outcome)
				if is_stopped then return end
				local next_poll_ms = options.poll_interval_ms
				if outcome.discriminator == "answer" then
					failure_count = 0
					if is_away then callback({ discriminator = "connected" }) end
					is_away = false
					local result_fields = schema.fields_from_json(outcome.value) or NO_FIELDS
					if result_fields.is ~= "same" then
						-- Without these headers, the site would seem to have changed at every request.
						last_validators = { etag = result_fields.etag, modified = result_fields.etag == nil and result_fields.modified or nil }
						callback({ discriminator = "changed", event_name = "feed", value = outcome.value })
					end
					local ttl = result_fields.ttl
					if type(ttl) == "number" then next_poll_ms = math.max(next_poll_ms, ttl * MS_PER_MINUTE) end
				else
					failure_count = math.min(failure_count + 1, MAX_INTERVAL_DOUBLINGS)
					next_poll_ms = next_poll_ms * 2 ^ failure_count
					local error_message = outcome.discriminator
					if outcome.discriminator == "not now" then
						error_message = outcome.error_message
						next_poll_ms = math.max(next_poll_ms, outcome.retry_after_ms or 0)
					elseif outcome.discriminator == "refused" then error_message = outcome.error_message elseif outcome.discriminator == "broken" then error_message = outcome.error_message else error_message = outcome.discriminator end
					is_away = true
					callback({ discriminator = "disconnected", error_message = error_message, reconnect_after_ms = next_poll_ms })
				end
				dependencies.schedule(poll, dependencies.now_ms() + next_poll_ms)
			end })
		end
		dependencies.schedule(poll, dependencies.now_ms())
		return function()
			is_stopped = true
			local running_operation = current_operation
			if running_operation then running_operation.cancel() end
		end
	end }
end

return M
