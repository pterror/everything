-- Hash functions and the encoding of their results. SHA-1 is only for the WebSocket handshake (RFC 6455, section 4.2.2) and for
-- signatures that other programs check with it. MD5 (RFC 1321) is
-- only for names that other programs also derive with it; it isn't secure. The hash functions return bytes, not hexadecimal digits.
local bit = require("bit")

local M = {}

local band, bnot, bor, bxor, rol, ror, rshift, tobit = bit.band, bit.bnot, bit.bor, bit.bxor, bit.rol, bit.ror, bit.rshift, bit.tobit
local byte, char, floor = string.byte, string.char, math.floor

local function big_endian_bytes_from_uint32(integer) return char(band(rshift(integer, 24), 255), band(rshift(integer, 16), 255), band(rshift(integer, 8), 255), band(integer, 255)) end

-- Returns the padding after a message of byte_count bytes (FIPS 180-4, section 5.1.1).
local function create_padding(byte_count)
	--: is(byte_count, Number)
	--: returns(String)
	return "\128" .. ("\0"):rep((55 - byte_count) % 64) .. big_endian_bytes_from_uint32(floor(byte_count * 8 / 2 ^ 32)) .. big_endian_bytes_from_uint32(tobit(byte_count * 8 % 2 ^ 32))
end
-- Returns the 16 big-endian words, from index 0, of each 64-byte block. The length has to be a multiple of 64.
local function split_into_blocks(bytes)
	--: is(bytes, String)
	--: returns(List(Map(Number, Number)))
	local word_blocks = {}
	--: is(word_blocks, List(Map(Number, Number)))
	for block_position = 1, #bytes, 64 do
		local words = {}
		--: is(words, Map(Number, Number))
		for i = 0, 15 do
			local word_position = block_position + 4 * i
			words[i] = tobit((byte(bytes, word_position) or 0) * 2 ^ 24 + (byte(bytes, word_position + 1) or 0) * 65536 + (byte(bytes, word_position + 2) or 0) * 256 + (byte(bytes, word_position + 3) or 0))
		end
		word_blocks[#word_blocks + 1] = words
	end
	return word_blocks
end

-- Reused for each block, to avoid allocations.
local SHA1_MESSAGE_SCHEDULE = {} --: is(SHA1_MESSAGE_SCHEDULE, List(Number))
for i = 1, 80 do SHA1_MESSAGE_SCHEDULE[i] = 0 end
-- Creates a SHA-1 digest of data that arrives in parts. finish_sha1() returns the hash; don't use the digest after that.
--: Sha1Digest = { add_sha1_bytes = Function({ String }, {}), finish_sha1 = Function({}, { String }) }
function M.create_sha1_digest()
	--: returns(Sha1Digest)
	local h0, h1, h2, h3, h4 = 0x67452301, tobit(0xEFCDAB89), tobit(0x98BADCFE), 0x10325476, tobit(0xC3D2E1F0)
	local schedule, remaining_bytes, byte_count = SHA1_MESSAGE_SCHEDULE, "", 0
	-- The complete 64-byte blocks in `bytes`.
	local function add_blocks(bytes)
		--: is(bytes, String)
		--: returns()
		for block_position = 1, #bytes - 63, 64 do
			for i = 1, 16 do
				local p, q, r, t = byte(bytes, block_position + 4 * i - 4, block_position + 4 * i - 1)
				schedule[i] = tobit((p or 0) * 16777216 + (q or 0) * 65536 + (r or 0) * 256 + (t or 0))
			end
			for i = 17, 80 do schedule[i] = rol(bxor(schedule[i - 3] or 0, schedule[i - 8] or 0, schedule[i - 14] or 0, schedule[i - 16] or 0), 1) end
			local a, b, c, d, e = h0, h1, h2, h3, h4
			for i = 1, 80 do
				local f, k = bxor(b, c, d), 0xCA62C1D6
				if i <= 20 then f, k = bor(band(b, c), band(bnot(b), d)), 0x5A827999
				elseif i <= 40 then k = 0x6ED9EBA1
				elseif i <= 60 then f, k = bor(band(b, c), band(b, d), band(c, d)), 0x8F1BBCDC end
				a, b, c, d, e = tobit(rol(a, 5) + f + e + k + (schedule[i] or 0)), a, rol(b, 30), c, d
			end
			h0, h1, h2, h3, h4 = tobit(h0 + a), tobit(h1 + b), tobit(h2 + c), tobit(h3 + d), tobit(h4 + e)
		end
	end
	return { add_sha1_bytes = function(bytes)
		byte_count = byte_count + #bytes
		bytes = remaining_bytes .. bytes
		local complete_blocks_length = #bytes - #bytes % 64
		add_blocks(bytes:sub(1, complete_blocks_length))
		remaining_bytes = bytes:sub(complete_blocks_length + 1)
	end, finish_sha1 = function()
		add_blocks(remaining_bytes .. create_padding(byte_count))
		return big_endian_bytes_from_uint32(h0) .. big_endian_bytes_from_uint32(h1) .. big_endian_bytes_from_uint32(h2) .. big_endian_bytes_from_uint32(h3) .. big_endian_bytes_from_uint32(h4)
	end }
end
function M.sha1(bytes)
	--: is(bytes, String)
	--: returns(String)
	local digest = M.create_sha1_digest()
	digest.add_sha1_bytes(bytes)
	return digest.finish_sha1()
end

-- The rotation amounts of each round, and the constants from the sines of 1 to 64 (RFC 1321, section 3.4).
local ROTATIONS, SINE_CONSTANTS = { { 7, 12, 17, 22 }, { 5, 9, 14, 20 }, { 4, 11, 16, 23 }, { 6, 10, 15, 21 } }, {}
--: is(ROTATIONS, List(List(Number)))
--: is(SINE_CONSTANTS, List(Number))
for i = 1, 64 do SINE_CONSTANTS[i] = tobit(floor(math.abs(math.sin(i)) * 2 ^ 32)) end

function M.md5(bytes)
	--: is(bytes, String)
	--: returns(String)
	-- MD5 is little-endian, unlike SHA-1 and SHA-256: this applies to its words and to the bit count at the end.
	local byte_count = #bytes
	local padded_bytes = bytes .. "\128" .. ("\0"):rep((55 - byte_count) % 64)
	local remaining_bit_count = byte_count * 8
	for _ = 1, 8 do
		padded_bytes = padded_bytes .. char(remaining_bit_count % 256)
		remaining_bit_count = floor(remaining_bit_count / 256)
	end
	local h0, h1, h2, h3 = 0x67452301, tobit(0xEFCDAB89), tobit(0x98BADCFE), 0x10325476
	for _, words in ipairs(split_into_blocks(padded_bytes)) do
		local a, b, c, d = h0, h1, h2, h3
		for i = 0, 63 do
			local round = floor(i / 16)
			local f, k = bxor(c, bor(b, bnot(d))), 7 * i % 16
			if round == 0 then f, k = bor(band(b, c), band(bnot(b), d)), i
			elseif round == 1 then f, k = bor(band(d, b), band(bnot(d), c)), (5 * i + 1) % 16
			elseif round == 2 then f, k = bxor(b, c, d), (3 * i + 5) % 16 end
			local rotations = ROTATIONS[round + 1]
			local sum = tobit(tobit(a + f) + (SINE_CONSTANTS[i + 1] or 0) + bit.bswap(words[k] or 0))
			a, d, c, b = d, c, b, tobit(b + rol(sum, rotations and rotations[i % 4 + 1] or 0))
		end
		h0, h1, h2, h3 = tobit(h0 + a), tobit(h1 + b), tobit(h2 + c), tobit(h3 + d)
	end
	local digest = ""
	for _, hash_word in ipairs({ h0, h1, h2, h3 }) do digest = digest .. big_endian_bytes_from_uint32(bit.bswap(hash_word)) end
	return digest
end

-- The first 32 bits of the fractional parts of the square roots of the first 8 primes, and of the cube roots of the first 64 (FIPS 180-4,
-- sections 5.3.3 and 4.2.2). A double is exact enough: it has 53 bits, of which at most 3 are before the point.
local INITIAL_HASH_WORDS, ROUND_CONSTANTS = {}, {}
--: is(INITIAL_HASH_WORDS, List(Number))
--: is(ROUND_CONSTANTS, List(Number))
local candidate = 2
while #ROUND_CONSTANTS < 64 do
	local is_prime = true
	for divisor = 2, floor(candidate ^ 0.5) do
		if candidate % divisor == 0 then is_prime = false end
	end
	if is_prime then
		if #INITIAL_HASH_WORDS < 8 then INITIAL_HASH_WORDS[#INITIAL_HASH_WORDS + 1] = tobit(floor(candidate ^ 0.5 % 1 * 2 ^ 32)) end
		ROUND_CONSTANTS[#ROUND_CONSTANTS + 1] = tobit(floor(candidate ^ (1 / 3) % 1 * 2 ^ 32))
	end
	candidate = candidate + 1
end

-- Reused for each block, to avoid allocations.
local MESSAGE_SCHEDULE = {} --: is(MESSAGE_SCHEDULE, List(Number))
for i = 1, 64 do MESSAGE_SCHEDULE[i] = 0 end
-- Updates hash_words with the complete 64-byte blocks in `bytes`. Keeps the words in local variables because this is called for each object
-- that is shown.
local function update_hash_words(hash_words, bytes)
	--: is(hash_words, List(Number))
	--: is(bytes, String)
	--: returns()
	local schedule = MESSAGE_SCHEDULE
	local h1, h2, h3, h4, h5, h6, h7, h8 = hash_words[1] or 0, hash_words[2] or 0, hash_words[3] or 0, hash_words[4] or 0, hash_words[5] or 0, hash_words[6] or 0, hash_words[7] or 0, hash_words[8] or 0
	for block_position = 1, #bytes - 63, 64 do
		for i = 1, 16 do
			local word_position = block_position + 4 * i - 4
			local p, q, r, t = byte(bytes, word_position, word_position + 3)
			schedule[i] = tobit((p or 0) * 16777216 + (q or 0) * 65536 + (r or 0) * 256 + (t or 0))
		end
		for i = 17, 64 do
			local x, y = schedule[i - 15] or 0, schedule[i - 2] or 0
			schedule[i] = tobit((schedule[i - 16] or 0) + bxor(ror(x, 7), ror(x, 18), rshift(x, 3)) + (schedule[i - 7] or 0) + bxor(ror(y, 17), ror(y, 19), rshift(y, 10)))
		end
		local a, b, c, d, e, f, g, h_word = h1, h2, h3, h4, h5, h6, h7, h8
		for i = 1, 64 do
			local t1 = h_word + bxor(ror(e, 6), ror(e, 11), ror(e, 25)) + bxor(band(e, f), band(bnot(e), g)) + (ROUND_CONSTANTS[i] or 0) + (schedule[i] or 0)
			local t2 = bxor(ror(a, 2), ror(a, 13), ror(a, 22)) + bxor(band(a, b), band(a, c), band(b, c))
			a, b, c, d, e, f, g, h_word = tobit(t1 + t2), a, b, c, tobit(d + t1), e, f, g
		end
		h1, h2, h3, h4 = tobit(h1 + a), tobit(h2 + b), tobit(h3 + c), tobit(h4 + d)
		h5, h6, h7, h8 = tobit(h5 + e), tobit(h6 + f), tobit(h7 + g), tobit(h8 + h_word)
	end
	hash_words[1], hash_words[2], hash_words[3], hash_words[4], hash_words[5], hash_words[6], hash_words[7], hash_words[8] = h1, h2, h3, h4, h5, h6, h7, h8
end

-- Creates a SHA-256 digest of data that arrives in parts. finish() returns the hash; don't use the digest after that.
--: Sha256Digest = { add_bytes = Function({ String }, {}), finish = Function({}, { String }) }
function M.create_sha256_digest()
	--: returns(Sha256Digest)
	local hash_words, remaining_bytes, byte_count = {}, "", 0
	--: is(hash_words, List(Number))
	for i, hash_word in ipairs(INITIAL_HASH_WORDS) do hash_words[i] = hash_word end
	local function add(bytes)
		--: is(bytes, String)
		--: returns()
		byte_count = byte_count + #bytes
		bytes = remaining_bytes .. bytes
		local complete_blocks_length = #bytes - #bytes % 64
		update_hash_words(hash_words, bytes:sub(1, complete_blocks_length))
		remaining_bytes = bytes:sub(complete_blocks_length + 1)
	end
	return { add_bytes = add, finish = function()
		update_hash_words(hash_words, remaining_bytes .. create_padding(byte_count))
		local parts = {}
		--: is(parts, List(String))
		for i, hash_word in ipairs(hash_words) do parts[i] = big_endian_bytes_from_uint32(hash_word) end
		return table.concat(parts)
	end }
end
function M.sha256(bytes)
	--: is(bytes, String)
	--: returns(String)
	local digest = M.create_sha256_digest()
	digest.add_bytes(bytes)
	return digest.finish()
end

function M.hex_from_bytes(bytes)
	--: is(bytes, String)
	--: returns(String)
	return (bytes:gsub(".", function(character)
		--: is(character, String)
		return ("%02x"):format(byte(character) or 0)
	end))
end

-- Takes each two hexadecimal digits as one byte, and keeps everything else.
function M.bytes_from_hex(text)
	--: is(text, String)
	--: returns(String)
	return (text:gsub("%x%x", function(digits)
		--: is(digits, String)
		return char(tonumber(digits, 16) or 0)
	end))
end

local BASE64_ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

-- The two characters for each 12-bit value. Encoding two at a time is faster for large data such as pictures.
local BASE64_PAIRS = {}
--: is(BASE64_PAIRS, Map(Number, String))
for i = 0, 4095 do BASE64_PAIRS[i] = BASE64_ALPHABET:sub(floor(i / 64) + 1, floor(i / 64) + 1) .. BASE64_ALPHABET:sub(i % 64 + 1, i % 64 + 1) end

function M.base64_from_bytes(bytes)
	--: is(bytes, String)
	--: returns(String)
	local parts, complete_groups_length = {}, #bytes - #bytes % 3
	--: is(parts, List(String))
	for position = 1, complete_groups_length, 3 do
		local a, b, c = byte(bytes, position, position + 2)
		local group_bits = (a or 0) * 65536 + (b or 0) * 256 + (c or 0)
		parts[#parts + 1] = BASE64_PAIRS[floor(group_bits / 4096)] or ""
		parts[#parts + 1] = BASE64_PAIRS[group_bits % 4096] or ""
	end
	for position = complete_groups_length + 1, #bytes, 3 do
		local a, b, c = byte(bytes, position) or 0, byte(bytes, position + 1), byte(bytes, position + 2)
		local group_bits = a * 65536 + (b or 0) * 256 + (c or 0)
		for k = 3, 0, -1 do
			local i = floor(group_bits / 64 ^ k) % 64 + 1
			parts[#parts + 1] = (k == 1 and not b or k == 0 and not c) and "=" or BASE64_ALPHABET:sub(i, i)
		end
	end
	return table.concat(parts)
end

local BASE64_VALUES = {}
--: is(BASE64_VALUES, Map(Number, Number))
for i = 0, 255 do BASE64_VALUES[i] = 0 end
for i = 1, #BASE64_ALPHABET do BASE64_VALUES[byte(BASE64_ALPHABET, i) or 0] = i - 1 end

-- Ignores characters that aren't in the Base64 alphabet, and everything from the first "=".
function M.bytes_from_base64(base64_text)
	--: is(base64_text, String)
	--: returns(String)
	if base64_text:find("[^%w+/=]") then base64_text = base64_text:gsub("[^%w+/=]", "") end
	base64_text = base64_text:sub(1, (base64_text:find("=", 1, true) or #base64_text + 1) - 1)
	local parts, complete_groups_length = {}, #base64_text - #base64_text % 16
	--: is(parts, List(String))
	local function bits_from_characters(a, b, c, d)
		--: is(a, Optional(Number)); is(b, Optional(Number)); is(c, Optional(Number)); is(d, Optional(Number))
		--: returns(Number)
		return (BASE64_VALUES[a or 0] or 0) * 262144 + (BASE64_VALUES[b or 0] or 0) * 4096 + (BASE64_VALUES[c or 0] or 0) * 64 + (BASE64_VALUES[d or 0] or 0)
	end
	for position = 1, complete_groups_length, 16 do
		local a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p = byte(base64_text, position, position + 15)
		local w, x, y, z = bits_from_characters(a, b, c, d), bits_from_characters(e, f, g, h), bits_from_characters(i, j, k, l), bits_from_characters(m, n, o, p)
		parts[#parts + 1] = string.char(floor(w / 65536), floor(w / 256) % 256, w % 256, floor(x / 65536), floor(x / 256) % 256, x % 256, floor(y / 65536), floor(y / 256) % 256, y % 256,
			floor(z / 65536), floor(z / 256) % 256, z % 256)
	end
	for position = complete_groups_length + 1, #base64_text, 4 do
		local b, c, d = byte(base64_text, position + 1), byte(base64_text, position + 2), byte(base64_text, position + 3)
		if not b then break end
		local group_bits = (BASE64_VALUES[byte(base64_text, position) or 0] or 0) * 262144 + (BASE64_VALUES[b] or 0) * 4096 + (BASE64_VALUES[c or 0] or 0) * 64 + (BASE64_VALUES[d or 0] or 0)
		parts[#parts + 1] = string.char(floor(group_bits / 65536), floor(group_bits / 256) % 256, group_bits % 256):sub(1, d and 3 or c and 2 or 1)
	end
	return table.concat(parts)
end

return M
