-- A client for files, calendars and contacts over HTTP: WebDAV (RFC 4918), CalDAV (RFC 4791), CardDAV (RFC 6352), synchronization (RFC
-- 6578) and extended MKCOL (RFC 5689).
--
-- The DTDs in these RFCs, which are in data/net, define the types of the requests and responses. Which method takes which element and which
-- headers is only described in prose there, so DAV_OPERATIONS has it.
--
-- The argument "href" is a path as the server writes it, with escapes; http.percent_encode(path, "/") creates one. Properties are
-- identified by their name if the RFCs define them, otherwise by "{namespace}name".
local dtd = require("net.dtd")
local json = require("web.json")
local routes = require("net.routes")
local schema = require("net.json_schema")
local services = require("net.service")
local streams = require("net.streams")
local types = require("net.service_types")
local xml = require("net.xml")
local xml_values = require("net.xml_values")
local percent_encoding = require("web.percent_encoding")

local M = {}

--: local Json = json.Json
--: local Type = types.DataType
-- The contents of rfc4918.dtd, rfc4791.dtd, rfc6352.dtd, rfc6578.dtd, rfc5689.dtd and dav.added.dtd, in this order.
--: DavSpecifications = { webdav_dtd = String, caldav_dtd = String, carddav_dtd = String, sync_collection_dtd = String, extended_mkcol_dtd = String, supplement_dtd = String }
--: DavService = { service_description = services.Service, routes = routes.Routes }

local DAV_NAMESPACE, CALDAV_NAMESPACE, CARDDAV_NAMESPACE = "DAV:", "urn:ietf:params:xml:ns:caldav", "urn:ietf:params:xml:ns:carddav"
local TEXT_TYPE, BYTES_TYPE = { discriminator = "text" }, { discriminator = "bytes" }
--: is(TEXT_TYPE, Type); is(BYTES_TYPE, Type)
local DEPTH_TYPE = { discriminator = "text", choices = { "0", "1", "infinity" } }
--: is(DEPTH_TYPE, Type)
local OVERWRITE_TYPE = { discriminator = "text", choices = { "T", "F" } }
--: is(OVERWRITE_TYPE, Type)

-- RFC 4918, section 10, and RFC 9110. By argument: the header and its type.
local HEADER_BY_ARGUMENT = { depth = { "Depth", DEPTH_TYPE }, destination = { "Destination", TEXT_TYPE }, overwrite = { "Overwrite", OVERWRITE_TYPE }, timeout = { "Timeout", TEXT_TYPE }, ["lock-token"] = { "Lock-Token", TEXT_TYPE },
	["if"] = { "If", TEXT_TYPE }, ["if-match"] = { "If-Match", TEXT_TYPE }, ["if-none-match"] = { "If-None-Match", TEXT_TYPE }, range = { "Range", TEXT_TYPE }, ["content-type"] = { "Content-Type", TEXT_TYPE } }
--: is(HEADER_BY_ARGUMENT, Map(String, { String, Type }))

-- header_arguments: "!" marks a required one. request_element, response_element: The namespace and the name of the element, or "bytes" for
-- the content itself. is_body_optional: The request can be sent without a body.
--: DavOperation = { name = String, method = String, header_arguments = String, request_element = Optional({ String, String }), response_element = Optional({ String, String }), is_body_optional = Optional(Boolean), documentation = String }
local DAV_OPERATIONS = {
	{ name = "propfind", method = "PROPFIND", header_arguments = "depth", request_element = { DAV_NAMESPACE, "propfind" }, response_element = { DAV_NAMESPACE, "multistatus" }, documentation = "What is there, and its properties." },
	{ name = "proppatch", method = "PROPPATCH", header_arguments = "if", request_element = { DAV_NAMESPACE, "propertyupdate" }, response_element = { DAV_NAMESPACE, "multistatus" }, documentation = "Changes properties." },
	{ name = "get", method = "GET", header_arguments = "range if-none-match", response_element = { "", "bytes" }, documentation = "The content." },
	{ name = "head", method = "HEAD", header_arguments = "", documentation = "Whether it's there, and as what." },
	{ name = "put", method = "PUT", header_arguments = "content-type if-match if-none-match if", request_element = { "", "bytes" }, documentation = "Replaces the content, or makes it." },
	{ name = "mkcol", method = "MKCOL", header_arguments = "if", request_element = { DAV_NAMESPACE, "mkcol" }, is_body_optional = true, documentation = "Makes a collection; with \"mkcol\", one of a kind, such as an address book." },
	{ name = "delete", method = "DELETE", header_arguments = "if-match if", response_element = { DAV_NAMESPACE, "multistatus" }, documentation = "With all that is in it." },
	{ name = "copy", method = "COPY", header_arguments = "destination! depth overwrite if", response_element = { DAV_NAMESPACE, "multistatus" }, documentation = "" },
	{ name = "move", method = "MOVE", header_arguments = "destination! overwrite if-match if", response_element = { DAV_NAMESPACE, "multistatus" }, documentation = "" },
	{ name = "lock", method = "LOCK", header_arguments = "depth timeout if", request_element = { DAV_NAMESPACE, "lockinfo" }, response_element = { DAV_NAMESPACE, "prop" }, documentation = "" },
	{ name = "unlock", method = "UNLOCK", header_arguments = "lock-token!", documentation = "" },
	{ name = "options", method = "OPTIONS", header_arguments = "", documentation = "What the server can do: the header DAV." },
	{ name = "sync-collection", method = "REPORT", header_arguments = "", request_element = { DAV_NAMESPACE, "sync-collection" }, response_element = { DAV_NAMESPACE, "multistatus" }, documentation = "What has changed since the sync-token that it gave the last time; all of it for an empty one." },
	{ name = "mkcalendar", method = "MKCALENDAR", header_arguments = "", request_element = { CALDAV_NAMESPACE, "mkcalendar" }, documentation = "Makes a calendar." },
	{ name = "calendar-query", method = "REPORT", header_arguments = "depth", request_element = { CALDAV_NAMESPACE, "calendar-query" }, response_element = { DAV_NAMESPACE, "multistatus" }, documentation = "Entries that a filter lets through." },
	{ name = "calendar-multiget", method = "REPORT", header_arguments = "", request_element = { CALDAV_NAMESPACE, "calendar-multiget" }, response_element = { DAV_NAMESPACE, "multistatus" }, documentation = "Several entries by their places." },
	{ name = "free-busy-query", method = "REPORT", header_arguments = "depth", request_element = { CALDAV_NAMESPACE, "free-busy-query" }, response_element = { "", "bytes" }, documentation = "When somebody is busy." },
	{ name = "addressbook-query", method = "REPORT", header_arguments = "depth", request_element = { CARDDAV_NAMESPACE, "addressbook-query" }, response_element = { DAV_NAMESPACE, "multistatus" }, documentation = "Contacts that a filter lets through." },
	{ name = "addressbook-multiget", method = "REPORT", header_arguments = "", request_element = { CARDDAV_NAMESPACE, "addressbook-multiget" }, response_element = { DAV_NAMESPACE, "multistatus" }, documentation = "Several contacts by their places." },
}
--: is(DAV_OPERATIONS, List(DavOperation))
local NO_FIELDS = {}
--: is(NO_FIELDS, schema.Fields)
local PROP_TYPE_NAME, PROPERTY_NAMES_TYPE_NAME = dtd.create_type_name(DAV_NAMESPACE, "prop"), "properties by name"

function M.service_from_specifications(specifications, method_registry)
	--: is(specifications, DavSpecifications)
	--: is(method_registry, String)
	--: returns(DavService)
	local reader = dtd.create_reader()
	reader.read_declarations(specifications.webdav_dtd, DAV_NAMESPACE)
	reader.read_declarations(specifications.extended_mkcol_dtd, DAV_NAMESPACE)
	reader.read_declarations(specifications.sync_collection_dtd, DAV_NAMESPACE)
	reader.read_declarations(specifications.caldav_dtd, CALDAV_NAMESPACE)
	reader.read_declarations(specifications.carddav_dtd, CARDDAV_NAMESPACE)
	-- supplement_dtd comes last because it corrects some declarations of the others.
	reader.read_declarations(specifications.supplement_dtd, DAV_NAMESPACE)

	reader.finish()
	local named_types = reader.named_types
	local fields, property_names, namespace_by_property = {}, {}, {}
	--: is(fields, List(types.Field)); is(property_names, List(String)); is(namespace_by_property, Map(String, String))
	local function add_property(namespace, name)
		--: is(namespace, String)
		--: is(name, String)
		--: returns()
		if namespace_by_property[name] then return end
		namespace_by_property[name] = namespace
		property_names[#property_names + 1] = name
		fields[#fields + 1] = { name = name, data_type = { discriminator = "named", name = dtd.create_type_name(namespace, name) }, is_required = false, xml_mapping = { name = name, xml_namespace = namespace, is_attribute = false, is_flattened = false } }
	end
	for _, property in ipairs(reader.properties) do add_property(property.xml_namespace, property.name) end
	-- These elements aren't properties but appear among them (RFC 4791, section 9.6; RFC 6352, section 10.4).
	add_property(CALDAV_NAMESPACE, "calendar-data")
	add_property(CARDDAV_NAMESPACE, "address-data")
	-- The DTD declares the content as "ANY".
	named_types[PROP_TYPE_NAME] = { discriminator = "record", fields = fields, additional_fields_type = types.create_any_type("a property that no RFC here has") }
	named_types[PROPERTY_NAMES_TYPE_NAME] = { discriminator = "list", element_type = { discriminator = "any_of", member_types = { { discriminator = "text", choices = property_names }, { discriminator = "text", pattern = "^{.*}.+$" } } } }

	-- A request for properties has only their names. A request that sets them and every response have their values.
	local function replace_prop_by_names(data_type)
		--: is(data_type, Type)
		--: returns(Type)
		local record = types.as_record(types.flatten_type(data_type, named_types))
		if not record then return data_type end
		local record_fields = {}
		--: is(record_fields, List(types.Field))
		for i, field in ipairs(record.fields) do
			local is_prop = field.name == "prop" and field.data_type.discriminator == "named" and field.data_type.name == PROP_TYPE_NAME
			record_fields[i] = is_prop and { name = "prop", data_type = { discriminator = "named", name = PROPERTY_NAMES_TYPE_NAME }, is_required = field.is_required, xml_mapping = field.xml_mapping } or field
		end
		return { discriminator = "record", fields = record_fields, additional_fields_type = nil }
	end

	-- Lines of IANA's registry of HTTP methods, such as "PROPFIND yes yes": safe and idempotent.
	local effect_by_method = {}
	--: is(effect_by_method, Map(String, OneOf("read_only", "idempotent", "non_idempotent", "unknown")))
	for method, is_safe, is_idempotent in method_registry:gmatch("(%S+) (%a+) (%a+)") do
		--: is(method, String)
		effect_by_method[method] = is_safe == "yes" and "read_only" or is_idempotent == "yes" and "idempotent" or "non_idempotent"
	end

	local operations, routes_by_operation = {}, {}
	--: is(operations, List(services.Operation)); is(routes_by_operation, routes.Routes)
	for _, dav_operation in ipairs(DAV_OPERATIONS) do
		local argument_fields = { { name = "href", data_type = TEXT_TYPE, is_required = true } }
		--: is(argument_fields, List(types.Field))
		local route = { method = dav_operation.method, path_template = "{href+}", parameter_locations = { { argument_name = "href", parameter_name = "href", discriminator = "path", style = "simple", is_exploded = false } }, response_descriptions = {}, security_requirements = { { "password" } }, headers = {} }
		--: is(route, routes.Route)
		for name, required_mark in dav_operation.header_arguments:gmatch("([%w-]+)(!?)") do
			--: is(name, String)
			local header = HEADER_BY_ARGUMENT[name]
			if header then
				argument_fields[#argument_fields + 1] = { name = name, data_type = header[2], is_required = required_mark == "!" }
				route.parameter_locations[#route.parameter_locations + 1] = { argument_name = name, parameter_name = header[1], discriminator = "header", style = "simple", is_exploded = false }
			end
		end
		local request_element, response_element = dav_operation.request_element, dav_operation.response_element
		if request_element and request_element[2] == "bytes" then
			argument_fields[#argument_fields + 1] = { name = "content", data_type = BYTES_TYPE, is_required = true }
			route.request_body = { argument_name = "content", media_type = "application/octet-stream", data_type = BYTES_TYPE }
		elseif request_element then
			local namespace, name = request_element[1], request_element[2]
			local element_type = { discriminator = "named", name = dtd.create_type_name(namespace, name) }
			--: is(element_type, Type)
			local requests_properties = dav_operation.method == "PROPFIND" or dav_operation.method == "REPORT"
			local argument_type = requests_properties and replace_prop_by_names(element_type) or element_type
			argument_fields[#argument_fields + 1] = { name = name, data_type = argument_type, is_required = not dav_operation.is_body_optional }
			route.request_body = { argument_name = name, media_type = "application/xml; charset=utf-8", data_type = argument_type, encode_body = function(value)
				local value_fields = schema.fields_from_json(value) or NO_FIELDS
				local requested_properties = requests_properties and schema.items_from_json(value_fields.prop)
				if not requested_properties then return xml.serialize(xml_values.element_from_value(value, element_type, named_types, name, namespace)) end
				local prop_element = xml.create_element("prop", DAV_NAMESPACE)
				for _, property in ipairs(requested_properties) do
					local property_name = type(property) == "string" and property or ""
					local given_namespace, given_name = property_name:match("^{(.*)}(.+)$")
					xml.append_element(prop_element, xml.create_element(given_name or property_name, given_namespace or namespace_by_property[property_name] or DAV_NAMESPACE))
				end
				local other_fields = {}
				--: is(other_fields, schema.Fields)
				for key, field_value in pairs(value_fields) do if key ~= "prop" then other_fields[key] = field_value end end
				local element, ordered_element = xml_values.element_from_value({ discriminator = "object", fields = other_fields }, element_type, named_types, name, namespace), xml.create_element(name, namespace)
				-- The DTD prescribes the order of the elements, and servers can insist on it. "prop" comes last only in sync-collection.
				if name ~= "sync-collection" then xml.append_element(ordered_element, prop_element) end
				for _, child in ipairs(xml.get_child_elements(element)) do xml.append_element(ordered_element, child) end
				if name == "sync-collection" then xml.append_element(ordered_element, prop_element) end
				return xml.serialize(ordered_element)
			end }
		end
		local result_type = { discriminator = "record", fields = { { name = "etag", data_type = TEXT_TYPE, is_required = false }, { name = "content", data_type = BYTES_TYPE, is_required = false } }, additional_fields_type = nil }
		--: is(result_type, Type)
		if response_element and response_element[2] == "bytes" then
			route.response_descriptions[1] = { status = "2XX", media_type = "*/*", data_type = BYTES_TYPE, body_field_name = "content", header_locations = { { argument_name = "etag", parameter_name = "ETag", discriminator = "header", style = "simple", is_exploded = false } } }
		elseif response_element then
			-- Either everything succeeded and the response has no body, or a multistatus describes each resource.
			result_type = { discriminator = "any_of", member_types = { { discriminator = "named", name = dtd.create_type_name(response_element[1], response_element[2]) }, { discriminator = "null" } } }
			local is_multistatus = response_element[2] == "multistatus"
			route.response_descriptions[1] = { status = is_multistatus and "207" or "2XX", media_type = "application/xml", data_type = { discriminator = "named", name = dtd.create_type_name(response_element[1], response_element[2]) }, header_locations = {} }
			-- Some servers send a text for people, such as "Created".
			if is_multistatus then route.response_descriptions[2] = { status = "2XX", media_type = "*/*", data_type = types.create_any_type("nothing that matters"), header_locations = {} } end
			if is_multistatus then result_type = { discriminator = "named", name = dtd.create_type_name(response_element[1], response_element[2]) } end
			if dav_operation.method ~= "PROPFIND" and dav_operation.method ~= "REPORT" and is_multistatus then result_type = { discriminator = "any_of", member_types = { result_type, types.create_any_type("all went well") } } end
		else
			local header_fields = { { name = "etag", data_type = TEXT_TYPE, is_required = false }, { name = "dav", data_type = TEXT_TYPE, is_required = false }, { name = "allow", data_type = TEXT_TYPE, is_required = false }, { name = "length", data_type = TEXT_TYPE, is_required = false },
				{ name = "content-type", data_type = TEXT_TYPE, is_required = false } }
			--: is(header_fields, List(types.Field))
			result_type = { discriminator = "record", fields = header_fields, additional_fields_type = types.create_any_type("") }
			local header_locations = {}
			--: is(header_locations, List(routes.ParameterLocation))
			for i, header_name in ipairs({ "ETag", "DAV", "Allow", "Content-Length", "Content-Type" }) do
				local field = header_fields[i]
				if field then header_locations[i] = { argument_name = field.name, parameter_name = header_name, discriminator = "header", style = "simple", is_exploded = false } end
			end
			route.response_descriptions[1] = { status = "2XX", media_type = "", data_type = types.create_any_type(""), body_field_name = "content", header_locations = header_locations }
		end
		routes_by_operation[dav_operation.name] = route
		-- The reports used here are read-only. The registry can't say that, because it covers every possible REPORT.
		operations[#operations + 1] = { name = dav_operation.name, documentation = dav_operation.documentation, argument_data_type = { discriminator = "record", fields = argument_fields, additional_fields_type = nil }, result_data_type = result_type, effect = dav_operation.method == "REPORT" and "read_only" or effect_by_method[dav_operation.method] or "unknown",
			has_partial_results = response_element ~= nil and response_element[2] == "bytes", is_deprecated = false }
	end
	return { service_description = { name = "WebDAV", description = "", operations = operations, named_types = named_types, gaps = {} }, routes = routes_by_operation }
end

-- options.base_path has to be "".
function M.connect(dependencies, connector, dav_service, options)
	--: is(dependencies, routes.HttpServiceDependencies)
	--: is(connector, streams.Connector)
	--: is(dav_service, DavService)
	--: is(options, routes.HttpServiceOptions)
	--: returns(services.Connection)
	local connection = routes.connect(dependencies, connector, dav_service.service_description, dav_service.routes, options)
	return { service_description = connection.service_description, call = function(name, arguments, handlers)
		-- routes escapes the path again.
		local decoded_arguments, href = {}, arguments.href
		--: is(decoded_arguments, services.Arguments)
		for key, argument in pairs(arguments) do decoded_arguments[key] = argument end
		if type(href) == "string" then decoded_arguments.href = percent_encoding.decode(href:gsub("^%a+://[^/]*", "")) end
		return connection.call(name, decoded_arguments, handlers)
	end }
end

return M
