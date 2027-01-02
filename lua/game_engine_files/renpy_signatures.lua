-- The signatures with which Ren'Py 8.1 and newer recognize the files that were written on the player's devices (renpy/savetoken.py). A game asks before it loads
-- a save without one, and ignores persistent data without one.
local ecdsa_p256_sha1 = require("cryptography.ecdsa_p256_sha1")
local hash = require("web.hash")

local M = {}

-- Returns the private keys, of 32 bytes, in the text of Ren'Py's file security_keys.txt, which is in the folder "tokens" beside the folders of the games' saves.
local function read_signing_keys(security_keys_text)
	--: is(security_keys_text, String)
	--: returns(List(String))
	local private_keys = {} --: is(private_keys, List(String))
	for encoded_key in ("\n" .. security_keys_text):gmatch("\n%s*signing%-key%s+([%w+/=]+)") do
		local is_decoded, der = pcall(function() return hash.bytes_from_base64(encoded_key) end)
		-- RFC 5915, section 3: version 1 and the octet string with the key. What follows says which curve it's for.
		local private_key, position_behind_key = nil, 1 --: is(private_key, Optional(String))
		if is_decoded and der then
			local _, prefix_end = der:find("\2\1\1\4\32", 1, true)
			if prefix_end then private_key, position_behind_key = der:sub(prefix_end + 1, prefix_end + 32), prefix_end + 33 end
			-- The object identifier of P-256 (RFC 5480, section 2.1.1.1).
			if private_key and der:find("\6\8\42\134\72\206\61\3\1\7", position_behind_key, true) then private_keys[#private_keys + 1] = private_key end
		end
	end
	return private_keys
end

-- The public key as the game stores it (RFC 5480, section 2).
local PUBLIC_KEY_DER_PREFIX = "\48\89\48\19\6\7\42\134\72\206\61\2\1\6\8\42\134\72\206\61\3\1\7\3\66\0\4"

-- Returns the text of the signatures of this data with all signing keys in security_keys_text, or nil if there is none.
function M.create_renpy_signatures(security_keys_text, signed_data, pause)
	--: is(security_keys_text, String); is(signed_data, String); is(pause, Function({}, {}))
	--: returns(Optional(String))
	local private_keys = read_signing_keys(security_keys_text)
	if #private_keys == 0 then return nil end
	local digest = hash.create_sha1_digest()
	for first_index = 1, #signed_data, 65536 do
		digest.add_sha1_bytes(signed_data:sub(first_index, first_index + 65535))
		pause()
	end
	local data_hash, lines = digest.finish_sha1(), {}
	--: is(lines, List(String))
	for _, private_key in ipairs(private_keys) do
		local key = ecdsa_p256_sha1.create_ecdsa_p256_key(private_key)
		if key then lines[#lines + 1] = "signature " .. hash.base64_from_bytes(PUBLIC_KEY_DER_PREFIX .. key.public_key_coordinates) .. " " .. hash.base64_from_bytes(key.sign_sha1_hash(data_hash)) .. "\n" end
		pause()
	end
	return #lines > 0 and table.concat(lines) or nil
end

-- Returns the data without the lines of signatures at its end, and these.
function M.split_off_signatures(signed_content)
	--: is(signed_content, String)
	--: returns(String, String)
	local signatures_start = #signed_content + 1
	while true do
		-- A signature of ML-DSA, which future versions add, has 7120 characters with its key.
		local tail_start = math.max(1, signatures_start - 16384)
		local line_offset = signed_content:sub(tail_start, signatures_start - 1):find("signature [%w+/=]+ [%w+/=]+\n$")
		if not line_offset then return signed_content:sub(1, signatures_start - 1), signed_content:sub(signatures_start) end
		local line_start = tail_start + line_offset - 1
		signatures_start = signed_content:sub(math.max(1, line_start - 6), line_start - 1) == "mldsa-" and line_start - 6 or line_start
	end
end

return M
