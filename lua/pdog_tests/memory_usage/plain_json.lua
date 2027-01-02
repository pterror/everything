-- JSON as plain Lua tables, unlike web.json, which keeps empty lists and empty objects apart. An empty table is written as a list, and null is read as nil.
--
--   plain_json(web_json) -> { parse_plain_json(text), serialize_plain_json(value) }
return function(web_json)
	local function plain_value_from_json_value(json_value)
		if type(json_value) ~= "table" then return json_value end
		if json_value.discriminator == "null" then return nil end
		local plain_table = {}
		for key, child in pairs(json_value.items or json_value.fields) do plain_table[key] = plain_value_from_json_value(child) end
		return plain_table
	end
	local function json_value_from_plain_value(plain_value)
		if type(plain_value) ~= "table" then return plain_value end
		local is_list = #plain_value > 0 or next(plain_value) == nil
		local children = {}
		for key, child in pairs(plain_value) do children[is_list and key or tostring(key)] = json_value_from_plain_value(child) end
		return is_list and { discriminator = "list", items = children } or { discriminator = "object", fields = children }
	end
	return {
		-- The compositor's tree of windows is nested deeper than web.json allows without a limit of its own.
		parse_plain_json = function(text) return plain_value_from_json_value(assert(web_json.parse(text, 200))) end,
		serialize_plain_json = function(value) return web_json.serialize(json_value_from_plain_value(value)) end,
	}
end
