-- Signs data with ECDSA on the curve P-256 with SHA-1 (FIPS 186-4, section 6), as Ren'Py does for its saves. SHA-1 is broken for data that somebody else
-- chooses, so nothing else should use this.
--
-- It doesn't take the same time for every key, so it must not run where somebody who shouldn't learn the key can measure it.
local bit = require("bit")
local hash = require("web.hash")

local M = {}

-- A 256-bit number is 11 limbs of 24 bits, the lowest first. So the sum of the products in one multiplication step stays below 2^53, up to which a Number is exact.
local LIMB_COUNT, LIMB_BASE = 11, 2 ^ 24
--: LargeInteger = List(Number)

local function large_integer_from_bytes(bytes)
	--: is(bytes, String)
	--: returns(LargeInteger)
	local padded_bytes = ("\0"):rep(3 * LIMB_COUNT - #bytes) .. bytes
	local limbs = {} --: is(limbs, LargeInteger)
	for i = 1, LIMB_COUNT do
		local p, q, r = padded_bytes:byte(3 * (LIMB_COUNT - i) + 1, 3 * (LIMB_COUNT - i) + 3)
		limbs[i] = (p or 0) * 65536 + (q or 0) * 256 + (r or 0)
	end
	return limbs
end
-- Returns 32 bytes.
local function bytes_from_large_integer(limbs)
	--: is(limbs, LargeInteger)
	--: returns(String)
	local parts = {} --: is(parts, List(String))
	for i = LIMB_COUNT, 1, -1 do
		local limb = limbs[i] or 0
		parts[#parts + 1] = string.char(math.floor(limb / 65536), math.floor(limb / 256) % 256, limb % 256)
	end
	return table.concat(parts):sub(2)
end
local function large_integer_from_hex(hex)
	--: is(hex, String)
	--: returns(LargeInteger)
	return large_integer_from_bytes((hex:gsub("%x%x", function(digits)
		--: is(digits, String)
		return string.char(tonumber(digits, 16) or 0)
	end)))
end
local function is_zero(limbs)
	--: is(limbs, LargeInteger)
	--: returns(Boolean)
	for i = 1, LIMB_COUNT do if limbs[i] ~= 0 then return false end end
	return true
end
local function is_less(a, b)
	--: is(a, LargeInteger); is(b, LargeInteger)
	--: returns(Boolean)
	for i = LIMB_COUNT, 1, -1 do if a[i] ~= b[i] then return (a[i] or 0) < (b[i] or 0) end end
	return false
end
-- a has to be at least b.
local function subtract(a, b)
	--: is(a, LargeInteger); is(b, LargeInteger)
	--: returns(LargeInteger)
	local difference, borrow = {}, 0 --: is(difference, LargeInteger)
	for i = 1, LIMB_COUNT do
		local limb = (a[i] or 0) - (b[i] or 0) - borrow
		borrow = limb < 0 and 1 or 0
		difference[i] = limb + borrow * LIMB_BASE
	end
	return difference
end

-- Arithmetic modulo a prime number. Operands are less than it, except for reduce_integer's, which is less than twice it.
-- multiply_integers(a, b): a * b.
-- invert_integer(a): The inverse of a, which must not be 0.
--: ModularArithmetic = { add_integers = Function({ LargeInteger, LargeInteger }, { LargeInteger }), subtract_integers = Function({ LargeInteger, LargeInteger }, { LargeInteger }), multiply_integers = Function({ LargeInteger, LargeInteger }, { LargeInteger }), invert_integer = Function({ LargeInteger }, { LargeInteger }), reduce_integer = Function({ LargeInteger }, { LargeInteger }) }
local function create_modular_arithmetic(modulus)
	--: is(modulus, LargeInteger)
	--: returns(ModularArithmetic)
	local function reduce(a)
		--: is(a, LargeInteger)
		--: returns(LargeInteger)
		return is_less(a, modulus) and a or subtract(a, modulus)
	end
	local function add(a, b)
		--: is(a, LargeInteger); is(b, LargeInteger)
		--: returns(LargeInteger)
		local sum, carry = {}, 0 --: is(sum, LargeInteger)
		for i = 1, LIMB_COUNT do
			local limb = (a[i] or 0) + (b[i] or 0) + carry
			carry = limb >= LIMB_BASE and 1 or 0
			sum[i] = limb - carry * LIMB_BASE
		end
		return reduce(sum)
	end
	-- Montgomery multiplication (Handbook of Applied Cryptography, algorithm 14.36): a * b / LIMB_BASE^LIMB_COUNT.
	-- negative_inverse: -1 / modulus modulo LIMB_BASE, found digit by digit, as the modulus is odd.
	local negative_inverse, product_with_modulus = 0, 1
	for bit_index = 0, 23 do
		if math.floor(product_with_modulus / 2 ^ bit_index) % 2 == 1 then
			negative_inverse = negative_inverse + 2 ^ bit_index
			product_with_modulus = (product_with_modulus + (modulus[1] or 0) * 2 ^ bit_index) % LIMB_BASE
		end
	end
	local function multiply_and_divide(a, b)
		--: is(a, LargeInteger); is(b, LargeInteger)
		--: returns(LargeInteger)
		local product, top_limb = {}, 0 --: is(product, LargeInteger)
		for i = 1, LIMB_COUNT do product[i] = 0 end
		for i = 1, LIMB_COUNT do
			local a_limb = a[i] or 0
			local lowest_limb = (product[1] or 0) + a_limb * (b[1] or 0)
			-- The product of two 24-bit numbers is exact.
			local factor = (lowest_limb % LIMB_BASE) * negative_inverse % LIMB_BASE
			local carry = (lowest_limb + factor * (modulus[1] or 0)) / LIMB_BASE
			for j = 2, LIMB_COUNT do
				local limb = (product[j] or 0) + a_limb * (b[j] or 0) + factor * (modulus[j] or 0) + carry
				carry = math.floor(limb / LIMB_BASE)
				product[j - 1] = limb - carry * LIMB_BASE
			end
			local last_limb = top_limb + carry
			top_limb = math.floor(last_limb / LIMB_BASE)
			product[LIMB_COUNT] = last_limb - top_limb * LIMB_BASE
		end
		return reduce(product)
	end
	local radix_square = { 1 } --: is(radix_square, LargeInteger)
	for i = 2, LIMB_COUNT do radix_square[i] = 0 end
	for _ = 1, 2 * 24 * LIMB_COUNT do radix_square = add(radix_square, radix_square) end
	local function multiply(a, b)
		--: is(a, LargeInteger); is(b, LargeInteger)
		--: returns(LargeInteger)
		return multiply_and_divide(multiply_and_divide(a, b), radix_square)
	end
	local two = { 2 } --: is(two, LargeInteger)
	for i = 2, LIMB_COUNT do two[i] = 0 end
	local inverting_exponent = bytes_from_large_integer(subtract(modulus, two))
	return { add_integers = add, subtract_integers = function(a, b) return is_less(a, b) and subtract(modulus, subtract(b, a)) or subtract(a, b) end, multiply_integers = multiply, reduce_integer = reduce, invert_integer = function(a)
		-- Fermat's little theorem: a^(modulus - 2).
		local power = nil --: is(power, Optional(LargeInteger))
		for byte_index = 1, 32 do
			local exponent_byte = inverting_exponent:byte(byte_index) or 0
			for bit_index = 7, 0, -1 do
				if power then power = multiply(power, power) end
				if bit.band(exponent_byte, bit.lshift(1, bit_index)) ~= 0 then power = power and multiply(power, a) or a end
			end
		end
		return power or a
	end }
end

-- SEC 2, section 2.4.2: The coordinates of the base point, its order, and the prime of the field. The curve is y^2 = x^3 - 3x + b.
local FIELD_PRIME = large_integer_from_hex("ffffffff00000001000000000000000000000000ffffffffffffffffffffffff")
local GROUP_ORDER = large_integer_from_hex("ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551")
local BASE_POINT_X = large_integer_from_hex("6b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296")
local BASE_POINT_Y = large_integer_from_hex("4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5")

-- Returns the coordinates of factor times the base point. factor: 32 bytes, of a number from 1 to the order minus 1.
local function multiply_base_point(field, factor)
	--: is(field, ModularArithmetic); is(factor, String)
	--: returns(LargeInteger, LargeInteger)
	local add, subtract_modular, multiply = field.add_integers, field.subtract_integers, field.multiply_integers
	-- Jacobian coordinates: x / z^2, y / z^3. nil as long as it's the point at infinity.
	local x, y, z = nil, BASE_POINT_Y, nil --: is(x, Optional(LargeInteger)); is(z, Optional(LargeInteger))
	local one = large_integer_from_bytes("\1")
	for byte_index = 1, 32 do
		local factor_byte = factor:byte(byte_index) or 0
		for bit_index = 7, 0, -1 do
			if x and z then
				-- https://hyperelliptic.org/EFD/g1p/auto-shortw-jacobian-3.html#doubling-dbl-2001-b
				local delta, gamma = multiply(z, z), multiply(y, y)
				local beta = multiply(x, gamma)
				local product = multiply(subtract_modular(x, delta), add(x, delta))
				local alpha = add(add(product, product), product)
				local beta_2 = add(beta, beta)
				local beta_4 = add(beta_2, beta_2)
				local new_x = subtract_modular(multiply(alpha, alpha), add(beta_4, beta_4))
				local y_plus_z = add(y, z)
				z = subtract_modular(subtract_modular(multiply(y_plus_z, y_plus_z), gamma), delta)
				local gamma_square = multiply(gamma, gamma)
				local gamma_square_2 = add(gamma_square, gamma_square)
				local gamma_square_4 = add(gamma_square_2, gamma_square_2)
				y = subtract_modular(multiply(alpha, subtract_modular(beta_4, new_x)), add(gamma_square_4, gamma_square_4))
				x = new_x
			end
			if bit.band(factor_byte, bit.lshift(1, bit_index)) ~= 0 then
				if x and z then
					-- https://hyperelliptic.org/EFD/g1p/auto-shortw-jacobian-3.html#addition-madd. The two points are never equal, as the factor is less than the order.
					local z_square = multiply(z, z)
					local h = subtract_modular(multiply(BASE_POINT_X, z_square), x)
					local r = subtract_modular(multiply(BASE_POINT_Y, multiply(z_square, z)), y)
					local h_square = multiply(h, h)
					local h_cube, v = multiply(h_square, h), multiply(x, h_square)
					local new_x = subtract_modular(subtract_modular(multiply(r, r), h_cube), add(v, v))
					y = subtract_modular(multiply(r, subtract_modular(v, new_x)), multiply(y, h_cube))
					x, z = new_x, multiply(z, h)
				else
					x, y, z = BASE_POINT_X, BASE_POINT_Y, one
				end
			end
		end
	end
	local z_inverse = field.invert_integer(z or one)
	local z_inverse_square = multiply(z_inverse, z_inverse)
	return multiply(x or one, z_inverse_square), multiply(y, multiply(z_inverse_square, z_inverse))
end

local SHA1_BLOCK_BYTES = 64
-- RFC 2104.
local function hmac_sha1(key, message)
	--: is(key, String); is(message, String)
	--: returns(String)
	key = key .. ("\0"):rep(SHA1_BLOCK_BYTES - #key)
	local function xor_key(pad_byte)
		--: is(pad_byte, Number)
		--: returns(String)
		return (key:gsub(".", function(character)
			--: is(character, String)
			return string.char(bit.bxor(character:byte() or 0, pad_byte))
		end))
	end
	return hash.sha1(xor_key(0x5C) .. hash.sha1(xor_key(0x36) .. message))
end

-- public_key_coordinates: x and y, of 32 bytes each.
-- sign_sha1_hash(sha1_hash): Returns r and s, of 32 bytes each.
--: EcdsaP256Key = { public_key_coordinates = String, sign_sha1_hash = Function({ String }, { String }) }
-- private_key: 32 bytes. Returns nil if they aren't a private key.
function M.create_ecdsa_p256_key(private_key)
	--: is(private_key, String)
	--: returns(Optional(EcdsaP256Key))
	local secret = large_integer_from_bytes(private_key)
	if #private_key ~= 32 or is_zero(secret) or not is_less(secret, GROUP_ORDER) then return nil end
	local field, scalars = create_modular_arithmetic(FIELD_PRIME), create_modular_arithmetic(GROUP_ORDER)
	local public_x, public_y = multiply_base_point(field, private_key)
	return { public_key_coordinates = bytes_from_large_integer(public_x) .. bytes_from_large_integer(public_y), sign_sha1_hash = function(sha1_hash)
		local message_number = large_integer_from_bytes(sha1_hash)
		-- RFC 6979, section 3.2: The secret number for each signature comes from the key and the hash, so it's never used for two different hashes.
		local hmac_value, hmac_key = ("\1"):rep(20), ("\0"):rep(20)
		local seed = private_key .. ("\0"):rep(12) .. sha1_hash
		hmac_key = hmac_sha1(hmac_key, hmac_value .. "\0" .. seed)
		hmac_value = hmac_sha1(hmac_key, hmac_value)
		hmac_key = hmac_sha1(hmac_key, hmac_value .. "\1" .. seed)
		hmac_value = hmac_sha1(hmac_key, hmac_value)
		while true do
			hmac_value = hmac_sha1(hmac_key, hmac_value)
			local candidate_bytes = hmac_value
			hmac_value = hmac_sha1(hmac_key, hmac_value)
			candidate_bytes = (candidate_bytes .. hmac_value):sub(1, 32)
			local candidate = large_integer_from_bytes(candidate_bytes)
			if not is_zero(candidate) and is_less(candidate, GROUP_ORDER) then
				local x = multiply_base_point(field, candidate_bytes)
				local r = scalars.reduce_integer(x)
				local s = scalars.multiply_integers(scalars.invert_integer(candidate), scalars.add_integers(message_number, scalars.multiply_integers(r, secret)))
				if not is_zero(r) and not is_zero(s) then return bytes_from_large_integer(r) .. bytes_from_large_integer(s) end
			end
			hmac_key = hmac_sha1(hmac_key, hmac_value .. "\0")
			hmac_value = hmac_sha1(hmac_key, hmac_value)
		end
	end }
end

return M
