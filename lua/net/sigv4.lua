-- AWS Signature Version 4, which authenticates requests to AWS and to S3-compatible services. Written by hand from
-- https://docs.aws.amazon.com/IAM/latest/UserGuide/reference_sigv-create-signed-request.html, because there is no machine-readable
-- specification.
local days = require("times.days")
local bit = require("bit")
local hash = require("web.hash")
local http = require("net.http")
local routes = require("net.routes")

local M = {}

-- session_token: Only for temporary credentials. host: Has to equal the Host header that net.http sends.
--: SigningKeys = { access_key_id = String, secret_access_key = String, session_token = Optional(String), region = String, service = String, host = String }

local SHA256_BLOCK_BYTES = 64

-- RFC 2104.
function M.hmac_sha256(key, message)
	--: is(key, String)
	--: is(message, String)
	--: returns(String)
	if #key > SHA256_BLOCK_BYTES then key = hash.sha256(key) end
	key = key .. ("\0"):rep(SHA256_BLOCK_BYTES - #key)
	local function xor_key(pad_byte)
		--: is(pad_byte, Number)
		--: returns(String)
		return (key:gsub(".", function(character)
			--: is(character, String)
			return string.char(bit.bxor(character:byte() or 0, pad_byte))
		end))
	end
	return hash.sha256(xor_key(0x5C) .. hash.sha256(xor_key(0x36) .. message))
end

-- Returns the UTC date and time in the ISO 8601 basic format, such as "20130524" and "20130524T000000Z".
local function format_basic_date_and_time(unix_seconds)
	--: is(unix_seconds, Number)
	--: returns(String, String)
	local unix_day, second_of_day = math.floor(unix_seconds / 86400), math.floor(unix_seconds % 86400)
	local date = ("%04d%02d%02d"):format(days.date_from_day_number(unix_day))
	return date, date .. ("T%02d%02d%02dZ"):format(math.floor(second_of_day / 3600), math.floor(second_of_day / 60) % 60, second_of_day % 60)
end

function M.create_request_signer(keys, now_unix_seconds)
	--: is(keys, SigningKeys)
	--: is(now_unix_seconds, Function({}, { Number }))
	--: returns(routes.SignRequest)
	return function(request, security_requirements)
		--: is(request, http.ClientRequest)
		--: is(security_requirements, List(List(String)))
		local date, date_time = format_basic_date_and_time(now_unix_seconds())
		local body_digest = hash.hex_from_bytes(hash.sha256(request.body))
		local added_headers = { { "X-Amz-Date", date_time }, { "X-Amz-Content-Sha256", body_digest } }
		--: is(added_headers, List(http.HeaderField))
		if keys.session_token then added_headers[#added_headers + 1] = { "X-Amz-Security-Token", keys.session_token or "" } end
		for _, requirement in ipairs(security_requirements) do
			for _, scheme in ipairs(requirement) do
				if scheme == "checksum" then added_headers[#added_headers + 1] = { "x-amz-checksum-sha256", hash.base64_from_bytes(hash.sha256(request.body)) } end
			end
		end
		for _, header in ipairs(added_headers) do request.headers[#request.headers + 1] = header end
		local values_by_name, header_names = { host = keys.host }, { "host" }
		--: is(values_by_name, Map(String, String)); is(header_names, List(String))
		for _, header in ipairs(request.headers) do
			local name = header[1]:lower()
			-- Proxies may change these headers.
			if name ~= "accept" and name ~= "user-agent" then
				local value = header[2]:gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " ")
				local earlier_value = values_by_name[name]
				if not earlier_value then header_names[#header_names + 1] = name end
				values_by_name[name] = earlier_value and earlier_value .. "," .. value or value
			end
		end
		table.sort(header_names)
		local header_lines = {}
		--: is(header_lines, List(String))
		for _, name in ipairs(header_names) do header_lines[#header_lines + 1] = name .. ":" .. (values_by_name[name] or "") .. "\n" end
		local path, query = request.target:match("^([^?]*)%??(.*)$")
		local query_parts = {}
		--: is(query_parts, List(String))
		for part in (query or ""):gmatch("[^&]+") do query_parts[#query_parts + 1] = part:find("=", 1, true) and part or part .. "=" end
		table.sort(query_parts)
		-- All services except S3 encode the path a second time.
		path = path or "/"
		if keys.service ~= "s3" then path = http.percent_encode(path, "/") end
		local signed_headers = table.concat(header_names, ";")
		local canonical_request = table.concat({ request.method, path, table.concat(query_parts, "&"), table.concat(header_lines), signed_headers, body_digest }, "\n")
		local credential_scope = date .. "/" .. keys.region .. "/" .. keys.service .. "/aws4_request"
		local string_to_sign = "AWS4-HMAC-SHA256\n" .. date_time .. "\n" .. credential_scope .. "\n" .. hash.hex_from_bytes(hash.sha256(canonical_request))
		local signing_key = "AWS4" .. keys.secret_access_key
		for part in (date .. "/" .. keys.region .. "/" .. keys.service .. "/aws4_request"):gmatch("[^/]+") do
			--: is(part, String)
			signing_key = M.hmac_sha256(signing_key, part)
		end
		local authorization = { "Authorization", "AWS4-HMAC-SHA256 Credential=" .. keys.access_key_id .. "/" .. credential_scope .. ", SignedHeaders=" .. signed_headers .. ", Signature=" .. hash.hex_from_bytes(M.hmac_sha256(signing_key, string_to_sign)) }
		--: is(authorization, http.HeaderField)
		request.headers[#request.headers + 1] = authorization
		return request, nil
	end
end

return M
