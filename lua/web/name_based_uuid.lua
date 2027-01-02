-- Creates the same UUID whenever it's given the same name, as an identifier for something that only has a name.
local hash = require("web.hash")

local M = {}

-- Returns a UUID of version 5 (RFC 9562, section 5.5) in lowercase.
-- namespace_uuid: The UUID of what the name is unique in, such as "6ba7b811-9dad-11d1-80b4-00c04fd430c8" for URLs. Whoever has names of another kind
--   generates a random UUID once and keeps it. Returns nil if it isn't a UUID.
function M.create_name_based_uuid(namespace_uuid, name)
	--: is(namespace_uuid, String); is(name, String)
	--: returns(Optional(String))
	if not namespace_uuid:find("^%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$") then return nil end
	local namespace_bytes = hash.bytes_from_hex((namespace_uuid:gsub("-", "")))
	local digits = hash.hex_from_bytes(hash.sha1(namespace_bytes .. name))
	local variant_digit = ("%x"):format(8 + (tonumber(digits:sub(17, 17), 16) or 0) % 4)
	return digits:sub(1, 8) .. "-" .. digits:sub(9, 12) .. "-5" .. digits:sub(14, 16) .. "-" .. variant_digit .. digits:sub(18, 20) .. "-" .. digits:sub(21, 32)
end

return M
