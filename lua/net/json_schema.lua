-- Reads JSON Schema into the types of net.service_types. OpenAPI, MCP, OpenRPC and Google's discovery documents use it to describe
-- themselves. All drafts from 4 to 2020-12 and the variants in OpenAPI 2.0 and 3.0 are read by the same code, because no keyword has two
-- meanings in them except exclusiveMinimum and exclusiveMaximum, which are a boolean or a number.
local json = require("web.json")
local urls = require("net.urls")
local types = require("net.service_types")

local M = {}

--: local Json = json.Json
--: local Type = types.DataType
--: local Field = types.Field
--: Gap = { schema_path = String, problem = String }
--: Fields = Map(String, Json)
--: JsonSchemaDocuments = { document_url = String, find_document = Function({ String }, { Optional(Json) }), unchecked_keywords = Set(String) }
--: is_data_type(JsonSchemaDocuments)
--: JsonSchemaReader = { referenced_types = types.NamedTypes, read_type = Function({ Json, String }, { Type }),
--:     read_referenced_types = Function({}, {}), resolve_reference = Function({ Json }, { Optional(Json) }) }

function M.fields_from_json(value)
	--: is(value, Optional(Json))
	--: returns(Optional(Fields))
	if type(value) == "table" and value.discriminator == "object" then return value.fields end
	return nil
end
function M.items_from_json(value)
	--: is(value, Optional(Json))
	--: returns(Optional(List(Json)))
	if type(value) == "table" and value.discriminator == "list" then return value.items end
	return nil
end
function M.text_from_json(value)
	--: is(value, Optional(Json))
	--: returns(Optional(String))
	return type(value) == "string" and value or nil
end
function M.number_from_json(value)
	--: is(value, Optional(Json))
	--: returns(Optional(Number))
	return type(value) == "number" and value or nil
end
local NO_FIELDS = {}
--: is(NO_FIELDS, Fields)
-- The field of this name if the value is an object that has it, otherwise nil.
function M.get_field_from_json_object(value, name)
	--: is(value, Optional(json.Json)); is(name, String)
	--: returns(Optional(json.Json))
	local fields = M.fields_from_json(value)
	return fields and fields[name]
end

local fields_from_json, items_of, text_of, number_of = M.fields_from_json, M.items_from_json, M.text_from_json, M.number_from_json

-- Returns the names in alphabetical order, so that the same description always gives the same result.
function M.list_sorted_names(fields)
	--: is(fields, Fields)
	--: returns(List(String))
	local names = {}
	--: is(names, List(String))
	for name in pairs(fields) do names[#names + 1] = name end
	table.sort(names)
	return names
end

local function resolve_json_pointer(document, pointer)
	--: is(document, Json)
	--: is(pointer, String)
	--: returns(Optional(Json))
	local value = document
	for part in pointer:gsub("^#", ""):gmatch("/([^/]*)") do
		--: is(part, String)
		part = part:gsub("%%(%x%x)", function(digits)
			--: is(digits, String)
			return string.char(tonumber(digits, 16) or 0)
		end):gsub("~1", "/"):gsub("~0", "~")
		local fields, items = fields_from_json(value), items_of(value)
		local inner = fields and fields[part] or items and items[(tonumber(part) or -1) + 1]
		if inner == nil then return nil end
		value = inner
	end
	return value
end

-- Returns the names in the order of the source text if it is known (json.read_in_order), otherwise in alphabetical order.
local function list_names_in_order(value)
	--: is(value, Optional(Json))
	--: returns(List(String))
	if type(value) ~= "table" or value.discriminator ~= "object" then return {} end
	return value.field_order or M.list_sorted_names(value.fields)
end

-- Keywords that a DataType can't express. Validation by the type alone misses their violations.
local UNCHECKED_KEYWORDS = { "if", "not", "contains", "multipleOf", "uniqueItems", "pattern", "propertyNames", "dependencies", "dependentRequired", "dependentSchemas", "minProperties", "maxProperties" }
-- Keywords that restrict a value further if they stand next to "$ref".
local CONSTRAINING_KEYWORDS = { "type", "properties", "required", "additionalProperties", "patternProperties", "enum", "const", "items", "prefixItems", "allOf", "anyOf", "oneOf", "minimum", "maximum" }
-- The values of these keywords contain no schemas.
local VALUE_KEYWORDS = { default = true, enum = true, const = true, examples = true, example = true } --: is(VALUE_KEYWORDS, Set(String))

-- document: What references such as "#/definitions/Pet" are resolved in.
-- gaps: The list to which the reader adds what it doesn't understand.
-- documents: For JSON Schema that can refer to other documents. The reader then also resolves "$id" and anchors, and sets
-- documents.unchecked_keywords for each keyword that the types can't express. nil if document stands for itself, as in OpenAPI.
-- Returns a reader. read_type(schema_value, schema_path) returns the DataType; schema_path is only used in gaps. referenced_types has
-- the types that references lead to. It is incomplete until read_referenced_types() has been called. Their names are the last part of the
-- reference, or the whole reference if that part is already taken.
function M.create_type_reader(document, gaps, documents)
	--: is(document, Json)
	--: is(gaps, List(Gap))
	--: is(documents, Optional(JsonSchemaDocuments))
	--: returns(JsonSchemaReader)
	local referenced_types, pointer_by_name, pending_pointers = {}, {}, {}
	--: is(referenced_types, types.NamedTypes)
	--: is(pointer_by_name, Map(String, String))
	--: is(pending_pointers, List(String))

	local function add_gap(schema_path, problem)
		--: is(schema_path, String); is(problem, String)
		--: returns()
		gaps[#gaps + 1] = { schema_path = schema_path, problem = problem }
	end

	-- Returns the name of the type that a reference leads to.
	local name_by_pointer = {}
	--: is(name_by_pointer, Map(String, String))
	local function name_from_pointer(pointer)
		--: is(pointer, String)
		--: returns(String)
		local known_name = name_by_pointer[pointer]
		if known_name then return known_name end
		-- With several documents, types from all of them share the names, so only whole references are unique.
		local name = documents and pointer or pointer:match("([^/#]+)$") or pointer
		if pointer_by_name[name] then name = pointer end
		pointer_by_name[name], name_by_pointer[pointer] = pointer, name
		pending_pointers[#pending_pointers + 1] = pointer
		return name
	end

	-- With several documents: the documents by URL, including those with an "$id"; the values by the URL of their anchor; and for each
	-- value the URL that its relative references are resolved against.
	local document_by_url, value_by_anchor, base_url_by_value, value_by_pointer = {}, {}, {}, {}
	--: is(document_by_url, Map(String, Json)); is(value_by_anchor, Map(String, Json)); is(base_url_by_value, Map(Json, String)); is(value_by_pointer, Map(String, Json))
	local function resolve_url(base_url, reference)
		--: is(base_url, String); is(reference, String)
		--: returns(String, String)
		local parsed_base = urls.parse_url(base_url)
		local parsed_url = parsed_base and urls.resolve_reference(parsed_base, reference) or urls.parse_url(reference)
		if not parsed_url then return base_url, reference:match("#(.*)$") or "" end
		local fragment = parsed_url.fragment or ""
		parsed_url.fragment = nil
		return urls.serialize_url(parsed_url), fragment
	end
	local function index_urls(value, base_url)
		--: is(value, Json); is(base_url, String)
		--: returns()
		if type(value) ~= "table" then return end
		if value.discriminator == "list" then
			for _, item in ipairs(value.items) do index_urls(item, base_url) end
			return
		end
		if value.discriminator ~= "object" then return end
		local fields = value.fields
		local id = text_of(fields["$id"]) or text_of(fields.id)
		if id then
			local url, fragment = resolve_url(base_url, id)
			if fragment ~= "" then value_by_anchor[url .. "#" .. fragment] = value
			else base_url, document_by_url[url] = url, value end
		end
		for _, keyword in ipairs({ "$anchor", "$dynamicAnchor" }) do
			local name = text_of(fields[keyword])
			if name then value_by_anchor[base_url .. "#" .. name] = value end
		end
		base_url_by_value[value] = base_url
		for name, field_value in pairs(fields) do if not VALUE_KEYWORDS[name] then index_urls(field_value, base_url) end end
	end
	if documents then
		document_by_url[documents.document_url] = document
		index_urls(document, documents.document_url)
	end
	-- Returns the name of the type that the reference leads to, or nil and the URL that wasn't found.
	local function find_reference_target(value, reference, document_set)
		--: is(value, Json); is(reference, String); is(document_set, JsonSchemaDocuments)
		--: returns(Optional(String), Optional(String))
		local url, fragment = resolve_url(base_url_by_value[value] or document_set.document_url, reference)
		local target_document = document_by_url[url]
		if target_document == nil then
			target_document = document_set.find_document(url)
			if target_document == nil then return nil, url end
			document_by_url[url] = target_document
			index_urls(target_document, url)
		end
		local target = nil --: is(target, Optional(Json))
		if fragment == "" then target = target_document elseif fragment:sub(1, 1) == "/" then target = resolve_json_pointer(target_document, "#" .. fragment) else target = value_by_anchor[url .. "#" .. fragment] end
		if target == nil then return nil, url .. "#" .. fragment end
		local pointer = url .. "#" .. fragment
		value_by_pointer[pointer] = target
		return name_from_pointer(pointer), nil
	end

	local read_type

	local function read_choices(fields, schema_path)
		--: is(fields, Fields)
		--: is(schema_path, String)
		--: returns(Optional(Type))
		local choices = items_of(fields.enum)
		if fields.const ~= nil then choices = { fields.const or false } end
		if not choices then return nil end
		local texts, numbers, other_values = {}, {}, {}
		--: is(texts, List(String)); is(numbers, List(Number)); is(other_values, List(Type))
		for _, choice in ipairs(choices) do
			if type(choice) == "string" then texts[#texts + 1] = choice
			elseif type(choice) == "number" then numbers[#numbers + 1] = choice
			elseif type(choice) == "boolean" then other_values[1] = { discriminator = "boolean" }
			elseif choice.discriminator == "null" then other_values[#other_values + 1] = { discriminator = "null" }
			else add_gap(schema_path, "a choice that is a list or a record") return types.create_any_type("one of several lists or records") end
		end
		-- Some descriptions write the choices of a text as numbers.
		if #numbers > 0 and fields.type == "string" then
			for _, n in ipairs(numbers) do texts[#texts + 1] = json.serialize_number(n) end
			return { discriminator = "text", choices = texts }
		end
		if #texts > 0 then other_values[#other_values + 1] = { discriminator = "text", choices = texts, format = text_of(fields.format) } end
		if #numbers > 0 then other_values[#other_values + 1] = { discriminator = "number", is_integer = fields.type == "integer", choices = numbers } end
		if #other_values == 1 then return other_values[1] end
		if #other_values == 0 then
			add_gap(schema_path, "a choice of nothing")
			return types.create_any_type("a choice of nothing")
		end
		return { discriminator = "any_of", member_types = other_values }
	end

	local function read_limit(fields, inclusive_keyword, exclusive_keyword, is_integer, step)
		--: is(fields, Fields)
		--: is(inclusive_keyword, String)
		--: is(exclusive_keyword, String)
		--: is(is_integer, Boolean)
		--: is(step, Number)
		--: returns(Optional(Number))
		-- An exclusive limit can only be expressed exactly for integers. For other numbers it is kept as an inclusive one: The service
		-- rejects the limit itself anyway.
		local inclusive_limit, exclusive_limit = number_of(fields[inclusive_keyword]), fields[exclusive_keyword]
		if type(exclusive_limit) == "number" then return is_integer and exclusive_limit + step or exclusive_limit end
		if inclusive_limit and exclusive_limit == true and is_integer then return inclusive_limit + step end
		return inclusive_limit
	end

	local function read_record(fields, schema_path)
		--: is(fields, Fields)
		--: is(schema_path, String)
		--: returns(Type)
		local required_names, record_fields = {}, {}
		--: is(required_names, Set(String)); is(record_fields, List(Field))
		for _, required_name in ipairs(items_of(fields.required) or {}) do
			if type(required_name) == "string" then required_names[required_name] = true end
		end
		local properties = fields_from_json(fields.properties) or {}
		for _, name in ipairs(list_names_in_order(fields.properties)) do
			local property = fields_from_json(properties[name]) or NO_FIELDS
			local xml_fields = fields_from_json(property.xml)
			-- Discovery documents and draft 3 have "required" at the property itself.
			local is_required = required_names[name] or property.required == true
			required_names[name] = nil
			local default_value = property.default
			local xml_mapping = nil
			--: is(xml_mapping, Optional(types.XmlMapping))
			local item_fields = fields_from_json(property.items)
			local item_xml_fields = item_fields and fields_from_json(item_fields.xml)
			if xml_fields or item_xml_fields then
				local item_name = item_xml_fields and text_of(item_xml_fields.name)
				local is_wrapped = xml_fields and xml_fields.wrapped == true
				xml_mapping = { name = xml_fields and text_of(xml_fields.name) or not is_wrapped and item_name or name, xml_namespace = xml_fields and text_of(xml_fields.namespace), is_attribute = xml_fields and xml_fields.attribute == true or false,
					is_flattened = not is_wrapped, item_name = item_name or name }
			end
			record_fields[#record_fields + 1] = { name = name, data_type = read_type(properties[name] or false, schema_path .. "." .. name), is_required = is_required or false,
				description = text_of(property.description) or text_of(property.title), default_value = default_value, is_response_only = property.readOnly == true, xml_mapping = xml_mapping }
		end
		-- Required properties without a description.
		local undescribed_names = {}
		--: is(undescribed_names, List(String))
		for name in pairs(required_names) do undescribed_names[#undescribed_names + 1] = name end
		table.sort(undescribed_names)
		for _, name in ipairs(undescribed_names) do
			add_gap(schema_path, "a required field that isn't described: " .. name)
			record_fields[#record_fields + 1] = { name = name, data_type = types.create_any_type("it isn't described"), is_required = true }
		end
		local additional_properties = fields.additionalProperties
		if additional_properties == nil then additional_properties = fields.unevaluatedProperties end
		-- The schema under "if" can allow more fields.
		if documents and fields.additionalProperties == nil and fields["if"] ~= nil then additional_properties = nil end
		local additional_fields_type = nil
		--: is(additional_fields_type, Optional(Type))
		if additional_properties == nil or additional_properties == true then additional_fields_type = types.create_any_type("other fields aren't ruled out")
		elseif additional_properties ~= false then additional_fields_type = read_type(additional_properties, schema_path .. ".*") end
		if documents and fields.patternProperties ~= nil then
			-- The type doesn't record which pattern a name matches, so any of these schemas can apply.
			local alternatives = {} --: is(alternatives, List(Type))
			for _, pattern in ipairs(list_names_in_order(fields.patternProperties)) do
				local pattern_schema = (fields_from_json(fields.patternProperties) or NO_FIELDS)[pattern]
				if pattern_schema ~= nil then alternatives[#alternatives + 1] = read_type(pattern_schema, schema_path .. "." .. pattern) end
			end
			if additional_fields_type then alternatives[#alternatives + 1] = additional_fields_type end
			if #alternatives > 1 then documents.unchecked_keywords.patternProperties = true end
			return { discriminator = "record", fields = record_fields, additional_fields_type = #alternatives > 1 and { discriminator = "any_of", member_types = alternatives } or alternatives[1] }
		end
		for _, pattern in ipairs(M.list_sorted_names(fields_from_json(fields.patternProperties) or {})) do
			local pattern_schema = (fields_from_json(fields.patternProperties) or NO_FIELDS)[pattern]
			local is_open = not additional_fields_type or additional_fields_type.discriminator == "any"
			if pattern_schema ~= nil and is_open then additional_fields_type = read_type(pattern_schema, schema_path .. "." .. pattern) end
		end
		return { discriminator = "record", fields = record_fields, additional_fields_type = additional_fields_type }
	end

	local function read_type_keyword(fields, type_name, schema_path)
		--: is(fields, Fields)
		--: is(type_name, String)
		--: is(schema_path, String)
		--: returns(Type)
		local format = text_of(fields.format)
		if type_name == "string" then
			-- "byte" means Base64 in OpenAPI 2.0 and 3.0, and contentEncoding means it in 3.1. The type stays a text, because Base64 is
			-- transferred as text.
			if format == "binary" then return { discriminator = "bytes" } end
			return { discriminator = "text", format = format or text_of(fields.contentEncoding), pattern = text_of(fields.pattern),
				min_length = number_of(fields.minLength), max_length = number_of(fields.maxLength) }
		elseif type_name == "integer" or type_name == "number" then
			local is_integer = type_name == "integer"
			return { discriminator = "number", is_integer = is_integer, format = format, min_value = read_limit(fields, "minimum", "exclusiveMinimum", is_integer, 1),
				max_value = read_limit(fields, "maximum", "exclusiveMaximum", is_integer, -1) }
		elseif type_name == "boolean" then return { discriminator = "boolean" }
		elseif type_name == "null" then return { discriminator = "null" }
		elseif type_name == "file" then return { discriminator = "bytes" }
		elseif type_name == "array" then
			local element_type = nil
			--: is(element_type, Optional(Type))
			local item_schemas = items_of(fields.prefixItems) or items_of(fields.items)
			if item_schemas then
				local alternatives = {}
				--: is(alternatives, List(Type))
				for i, item_schema in ipairs(item_schemas) do alternatives[#alternatives + 1] = read_type(item_schema, schema_path .. "[" .. i .. "]") end
				element_type = #alternatives == 1 and alternatives[1] or #alternatives > 0 and { discriminator = "any_of", member_types = alternatives } or types.create_any_type("items without a type")
			elseif fields.items ~= nil then element_type = read_type(fields.items or false, schema_path .. "[]")
			else element_type = types.create_any_type("items without a type") end
			return { discriminator = "list", element_type = element_type, min_items = number_of(fields.minItems), max_items = number_of(fields.maxItems) }
		elseif type_name == "object" then return read_record(fields, schema_path) end
		if type_name == "any" then return types.create_any_type("any") end
		add_gap(schema_path, "an unknown type: " .. type_name)
		return types.create_any_type("an unknown type: " .. type_name)
	end

	local function guess_type_name(fields)
		--: is(fields, Fields)
		--: returns(Optional(String))
		if fields.properties ~= nil or fields.additionalProperties ~= nil or fields.required ~= nil or fields.patternProperties ~= nil then return "object" end
		if fields.items ~= nil or fields.prefixItems ~= nil then return "array" end
		if fields.pattern ~= nil or fields.minLength ~= nil or fields.maxLength ~= nil then return "string" end
		if fields.minimum ~= nil or fields.maximum ~= nil then return "number" end
		return nil
	end

	function read_type(schema_value, schema_path)
		--: is(schema_value, Json)
		--: is(schema_path, String)
		--: returns(Type)
		if type(schema_value) == "boolean" then return types.create_any_type(schema_value and "anything" or "nothing fits") end
		local fields = fields_from_json(schema_value)
		if not fields then
			add_gap(schema_path, "a schema that isn't one")
			return types.create_any_type("a schema that isn't one")
		end
		local parts = {}
		--: is(parts, List(Type))
		local reference = text_of(fields["$ref"])
		if documents then
			reference = reference or text_of(fields["$dynamicRef"]) or text_of(fields["$recursiveRef"])
			for _, keyword in ipairs(UNCHECKED_KEYWORDS) do if fields[keyword] ~= nil then documents.unchecked_keywords[keyword] = true end end
			if reference then
				local name, missing_url = find_reference_target(schema_value, reference, documents)
				if not name then
					add_gap(schema_path, "a reference to what isn't there: " .. (missing_url or reference))
					return types.create_any_type("it's described in " .. (missing_url or reference))
				end
				local sibling_fields, has_constraints = {}, false --: is(sibling_fields, Fields)
				for key, field_value in pairs(fields) do if key ~= "$ref" and key ~= "$dynamicRef" and key ~= "$recursiveRef" then sibling_fields[key] = field_value end end
				for _, keyword in ipairs(CONSTRAINING_KEYWORDS) do has_constraints = has_constraints or sibling_fields[keyword] ~= nil end
				local named_type = { discriminator = "named", name = name } --: is(named_type, Type)
				if not has_constraints then return named_type end
				local sibling_schema = { discriminator = "object", fields = sibling_fields } --: is(sibling_schema, Json)
				base_url_by_value[sibling_schema] = base_url_by_value[schema_value]
				return { discriminator = "all_of", member_types = { named_type, read_type(sibling_schema, schema_path) } }
			end
		end
		if reference then
			-- In discovery documents, a reference is only the name of another schema.
			if not reference:find("[#/]") and not reference:find("%.%a+$") then reference = "#/schemas/" .. reference end
			if reference:sub(1, 1) ~= "#" then
				add_gap(schema_path, "a reference to another document: " .. reference)
				return types.create_any_type("it's described in " .. reference)
			end
			if resolve_json_pointer(document, reference) == nil then
				add_gap(schema_path, "a reference to nothing: " .. reference)
				return types.create_any_type("a reference to nothing: " .. reference)
			end
			return { discriminator = "named", name = reference == "#" and name_from_pointer("#/itself") or name_from_pointer(reference) }
		end
		local is_nullable = fields.nullable == true or fields["x-nullable"] == true
		local choice_type = read_choices(fields, schema_path)
		local type_names = items_of(fields.type)
		if choice_type then parts[#parts + 1] = choice_type
		elseif type_names then
			local alternatives = {}
			--: is(alternatives, List(Type))
			for _, type_name in ipairs(type_names) do
				if type(type_name) == "string" then alternatives[#alternatives + 1] = read_type_keyword(fields, type_name, schema_path) end
			end
			parts[#parts + 1] = #alternatives == 1 and alternatives[1] or { discriminator = "any_of", member_types = alternatives }
		else
			local type_name = text_of(fields.type) or guess_type_name(fields)
			if type_name then parts[#parts + 1] = read_type_keyword(fields, type_name, schema_path) end
		end
		local is_record = fields.properties ~= nil
		for _, part_schema in ipairs(items_of(fields.allOf) or {}) do parts[#parts + 1] = read_type(part_schema, schema_path) end
		for _, keyword in ipairs({ "oneOf", "anyOf" }) do
			local alternative_schemas = items_of(fields[keyword])
			if alternative_schemas and #alternative_schemas > 0 then
				local alternatives = {}
				--: is(alternatives, List(Type))
				for i, alternative_schema in ipairs(alternative_schemas) do
					-- An alternative that only has "required" says which fields belong together, not what they are.
					local alternative_fields = fields_from_json(alternative_schema)
					local says_only_required = alternative_fields and alternative_fields.required ~= nil and alternative_fields.properties == nil and alternative_fields["$ref"] == nil and alternative_fields.type == nil and alternative_fields.allOf == nil
					if not says_only_required then alternatives[#alternatives + 1] = read_type(alternative_schema, schema_path .. " (" .. i .. ")") elseif documents then documents.unchecked_keywords[keyword] = true end
				end
				if #alternatives == 1 then parts[#parts + 1] = alternatives[1]
				elseif #alternatives > 0 then parts[#parts + 1] = { discriminator = "any_of", member_types = alternatives } end
			end
		end
		local result = types.create_any_type("no type is given")
		--: is(result, Type)
		if #parts == 1 then result = parts[1] or result
		elseif #parts > 1 then
			-- `type: object` next to allOf adds nothing.
			local first_part = parts[1]
			local is_empty = first_part and first_part.discriminator == "record" and #first_part.fields == 0 and not is_record
			if is_empty then table.remove(parts, 1) end
			if #parts == 1 then result = parts[1] or result else result = { discriminator = "all_of", member_types = parts } end
		end
		if is_nullable then
			local alternatives = { result, { discriminator = "null" } }
			--: is(alternatives, List(Type))
			return { discriminator = "any_of", member_types = alternatives }
		end
		return result
	end

	local function read_referenced_types()
		--: returns()
		while #pending_pointers > 0 do
			local pointer = table.remove(pending_pointers) or ""
			local value = value_by_pointer[pointer]
			if value == nil then value = resolve_json_pointer(document, pointer == "#/itself" and "#" or pointer) end
			local name = name_by_pointer[pointer] or pointer
			if value ~= nil then referenced_types[name] = read_type(value, name) end
		end
	end

	local function resolve_reference(value)
		--: is(value, Json)
		--: returns(Optional(Json))
		for _ = 1, 16 do
			local fields = fields_from_json(value)
			local reference = fields and text_of(fields["$ref"])
			if not reference then return value end
			if reference:sub(1, 1) ~= "#" then return nil end
			local target = resolve_json_pointer(document, reference)
			if target == nil then return nil end
			value = target
		end
		return nil
	end

	return { referenced_types = referenced_types, read_type = read_type, read_referenced_types = read_referenced_types, resolve_reference = resolve_reference }
end

return M
