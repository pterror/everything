-- A Type (net.service_types) as a JSON Schema for other programs, of draft 7: https://json-schema.org/draft-07 is what Taplo reads (Even Better TOML in VS Code).
--
--   schema_of(type, title, comment) -> the schema. comment: for its $comment, which programs ignore, or nil
local json = require("web.json")
local types = require("net.service_types")

--: local Json = json.Json
--: local Type = types.DataType

local function object(fields)
	--: is(fields, Map(String, Json))
	--: returns(Json)
	return { discriminator = "object", fields = fields }
end

local function of(type_)
	--: is(type_, Type)
	--: returns(Map(String, Json))
	local out = {} --: is(out, Map(String, Json))
	if type_.discriminator == "text" then
		out.type, out.pattern, out.minLength, out.maxLength = "string", type_.pattern, type_.min_length, type_.max_length
		if type_.choices then
			local items = {} --: is(items, List(Json))
			for i, one in ipairs(type_.choices) do items[i] = one end
			out.enum = { discriminator = "list", items = items }
		end
	elseif type_.discriminator == "number" then
		out.type, out.minimum, out.maximum = type_.is_integer and "integer" or "number", type_.min_value, type_.max_value
	elseif type_.discriminator == "boolean" then out.type = "boolean"
	elseif type_.discriminator == "list" then
		out.type, out.items, out.minItems, out.maxItems = "array", object(of(type_.element_type)), type_.min_items, type_.max_items
	elseif type_.discriminator == "any_of" then
		local items = {} --: is(items, List(Json))
		for i, one in ipairs(type_.member_types) do items[i] = object(of(one)) end
		out.anyOf = { discriminator = "list", items = items }
	elseif type_.discriminator == "record" then
		local fields, required = {}, {} --: is(fields, Map(String, Json)); is(required, List(Json))
		for _, one in ipairs(type_.fields) do
			local own = of(one.data_type)
			own.description = one.description
			fields[one.name] = object(own)
			if one.is_required then required[#required + 1] = one.name end
		end
		out.type, out.properties, out.additionalProperties = "object", object(fields), false
		local others = type_.additional_fields_type
		if others then out.additionalProperties = object(of(others)) end
		if #required > 0 then out.required = { discriminator = "list", items = required } end
	else
		-- Anything.
	end
	return out
end

return function(type_, title, comment)
	--: is(type_, Type); is(title, String); is(comment, Optional(String))
	local out = of(type_)
	out["$schema"], out["$comment"], out.title = "http://json-schema.org/draft-07/schema#", comment, title
	return object(out)
end
