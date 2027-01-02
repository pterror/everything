-- lua/vector_operations: the plain Lua version and the vector version of an operation write the same pixels and raise the same
-- errors, the pixels are right, nothing outside of the given pixels is read or written, and no memory is writable and
-- executable.
local support = ...
local eq = support.eq

local bit = require("bit")
local pixel_expressions = require("vector_operations.pixel_expressions")
local premultiplied_source_over_blending = require("draw.premultiplied_source_over_blending")
local generated_pixel_row_blender = require("draw.generated_pixel_row_blender")
local bind = support.bind()
local memory = bind.memory
local plain, sse2 = support.vector_operation_compilers(bind)

-- The same numbers each run.
local state = 1
local function random(least, greatest)
	state = (state * 48271) % 2147483647
	return least + state % (greatest - least + 1)
end
local function random_word() return (random(0, 65535) * 65536 + random(0, 65535)) end
local function random_words(count)
	local words = {}
	for i = 1, count do
		local kind = random(1, 6)
		words[i] = kind == 1 and 0 or kind == 2 and 4294967295 or random_word()
	end
	return words
end
local function pixels_of(words)
	local pixels = memory.UInt32s(#words)
	for i, word in ipairs(words) do pixels:set(i - 1, word) end
	return pixels
end
local function check_pixels(pixels, expected_words, where)
	for i, word in ipairs(expected_words) do eq(pixels:get(i - 1), word, where .. ", pixel " .. (i - 1)) end
end

-- What source over has to write, written by hand: each channel is the source's plus the destination's times
-- (255 - source alpha) / 255, rounded. As two channels are added in one 32-bit word, a sum above 255, which only a source that
-- isn't premultiplied gives, carries into the next channel.
local function composite_by_hand(destination, source)
	local share = 255 - bit.rshift(source, 24)
	local function scaled(channel) return math.floor((channel * share + 128 + math.floor((channel * share + 128) / 256)) / 256) end
	local d0, d1, d2, d3 = destination % 256, math.floor(destination / 256) % 256, math.floor(destination / 65536) % 256, math.floor(destination / 16777216)
	local red_and_blue = bit.band(source, 0x00ff00ff) % 4294967296 + scaled(d0) + scaled(d2) * 65536
	local alpha_and_green = bit.band(source, 0xff00ff00) % 4294967296 + scaled(d1) * 256 + scaled(d3) * 16777216
	return bit.bor(red_and_blue % 4294967296, alpha_and_green % 4294967296) % 4294967296
end

local function random_mask_bytes(count)
	local mask_bytes = {}
	for i = 1, count do
		local kind = random(1, 4)
		mask_bytes[i] = kind == 1 and 0 or kind == 2 and 255 or random(0, 255)
	end
	return mask_bytes
end
local function bytes_of(mask_bytes)
	local memory_of_mask = memory.Bytes(#mask_bytes)
	for i, mask_byte in ipairs(mask_bytes) do memory_of_mask:set(i - 1, mask_byte) end
	return memory_of_mask
end

-- What drawing a color through a mask has to write, written by hand: the share of the opaque color is the mask's byte times the
-- color's alpha / 255, rounded up to the next of 256 steps, and each channel is the weighted mean, rounded.
local function mix_color_by_hand(destination, mask_byte, color)
	local share = math.floor((mask_byte * math.floor(color / 16777216) + 255) / 256)
	local mixed = 0
	for shift = 0, 3 do
		local color_channel, destination_channel = shift == 3 and 255 or math.floor(color / 256 ^ shift) % 256, math.floor(destination / 256 ^ shift) % 256
		local sum = color_channel * share + destination_channel * (255 - share) + 128
		mixed = mixed + math.floor((sum + math.floor(sum / 256)) / 256) * 256 ^ shift
	end
	return mixed
end

local function message_of(f, ...)
	local ok, why = pcall(f, ...)
	if ok then error("was let through", 2) end
	return (why:gsub("^.-:%d+: ", ""))
end

local function versions_of(expression)
	return { plain.compile_pixel_row_operation(expression), sse2 and sse2.compile_pixel_row_operation(expression) }
end
local function color_through_mask_versions()
	local function blend(compiler) return generated_pixel_row_blender.create_generated_pixel_row_blender(compiler).blend_color_through_mask end
	return { blend(plain), sse2 and blend(sse2) }
end
local function source_over_versions()
	local blend = premultiplied_source_over_blending.compile_premultiplied_source_over_blending
	return { blend(plain), sse2 and blend(sse2) }
end

local T = {}

function T.only_the_files_that_docs_c_md_names_get_the_raw_functions()
	local RAW_FUNCTION_NAMES = { "find_uint32_memory_address", "find_bytes_memory_address", "load_pixel_row_code", "load_masked_pixel_row_code", "executable_memory", "load_plain_lua_row_function_factory", "load_plain_lua_masked_row_function_factory",
		"load_sse2_row_function_factory", "load_sse2_masked_row_function_factory" }
	local docs_entry = assert(support.read(support.root .. "/docs/c.md"):match("\n%- The files that get the functions that reach memory by address([^\n]*)"), "the entry in docs/c.md")
	local files_listed_in_docs = {}
	for path in docs_entry:gmatch("`(lua/[%w_/]+%.lua)`") do files_listed_in_docs[path] = true end
	-- The test itself, which the entry also mentions, is one of the tests.
	files_listed_in_docs["lua/pdog_tests/vector_operations_test.lua"] = nil

	local file_system = support.files.get_file_system()
	local files_naming_raw_functions, searched_file_count = {}, 0
	local function search_lua_files_in(directory)
		for _, directory_entry in ipairs(assert(file_system.list_directory(support.root .. "/" .. directory))) do
			local path = directory .. "/" .. directory_entry.name
			if directory_entry.file_type == "dir" then
				if path ~= "lua/pdog_tests" then search_lua_files_in(path) end
			elseif path:find("%.lua$") then
				searched_file_count = searched_file_count + 1
				local text = " " .. support.read(support.root .. "/" .. path)
				for _, name in ipairs(RAW_FUNCTION_NAMES) do
					if text:find("%f[%w_]" .. name .. "%f[^%w_]") then files_naming_raw_functions[path] = true end
				end
			end
		end
	end
	search_lua_files_in("lua")
	assert(searched_file_count > 1000, searched_file_count)
	for path in pairs(files_naming_raw_functions) do assert(files_listed_in_docs[path], path .. " names a raw function, but docs/c.md doesn't name the file") end
	for path in pairs(files_listed_in_docs) do assert(files_naming_raw_functions[path], "docs/c.md names " .. path .. ", which names no raw function") end
end

function T.the_pixels_are_right_if_the_system_refuses_executable_memory()
	local _, compiler_refused_executable_memory = support.vector_operation_compilers(bind, { load_pixel_row_code = function() return nil end, load_masked_pixel_row_code = function() return nil end })
	if not compiler_refused_executable_memory then return end
	local blend = premultiplied_source_over_blending.compile_premultiplied_source_over_blending(compiler_refused_executable_memory)
	local destination_words, source_words = random_words(11), random_words(11)
	local destination = pixels_of(destination_words)
	blend(destination, 0, pixels_of(source_words), 0, 11)
	for i = 1, 11 do eq(destination:get(i - 1), composite_by_hand(destination_words[i], source_words[i])) end
	local mask_bytes, masked_destination = random_mask_bytes(11), pixels_of(destination_words)
	generated_pixel_row_blender.create_generated_pixel_row_blender(compiler_refused_executable_memory).blend_color_through_mask(masked_destination, 0, bytes_of(mask_bytes), 0, 11, 0xc0804020)
	for i = 1, 11 do eq(masked_destination:get(i - 1), mix_color_by_hand(destination_words[i], mask_bytes[i], 0xc0804020)) end
end

-- Machine code gets the pixel count as a signed 32-bit integer, so a larger one must not reach it. The memory is only said to
-- be that large, so a call that were let through would end the process at the guard page.
function T.more_pixels_than_machine_code_can_count_are_refused()
	local guarded = support.create_pixels_between_guard_pages()
	local function find_guarded_memory_address(pixels)
		local address = guarded.find_uint32_memory_address(pixels)
		return address, 2 ^ 40, true
	end
	local function find_guarded_mask_address(mask_bytes) return guarded.find_bytes_memory_address(mask_bytes), 2 ^ 40, false end
	local guarded_plain, guarded_sse2 = support.vector_operation_compilers({ find_uint32_memory_address = find_guarded_memory_address, find_bytes_memory_address = find_guarded_mask_address })
	for _, compiler in ipairs({ guarded_plain, guarded_sse2 }) do
		local blend = premultiplied_source_over_blending.compile_premultiplied_source_over_blending(compiler)
		local pixels = guarded.place_pixels({ 1 }, true)
		for _, count in ipairs({ 2 ^ 31, 2 ^ 32, 2 ^ 32 + 1 }) do
			local message = message_of(blend, pixels, 0, pixels, 2 ^ 33, count)
			assert(message:find("from 0 to 2147483647", 1, true), message)
			message = message_of(generated_pixel_row_blender.create_generated_pixel_row_blender(compiler).blend_color_through_mask, pixels, 0, guarded.place_mask_bytes({ 1 }, true), 0, count, 0)
			assert(message:find("from 0 to 2147483647", 1, true), message)
		end
	end
end

function T.source_over_writes_what_is_computed_by_hand()
	local versions = source_over_versions()
	for trial = 1, 3000 do
		local count, destination_first, source_first = random(0, 19), random(0, 3), random(0, 3)
		local destination_words, source_words = random_words(destination_first + count + random(0, 3)), random_words(source_first + count)
		local expected = { unpack(destination_words) }
		for i = 1, count do expected[destination_first + i] = composite_by_hand(destination_words[destination_first + i], source_words[source_first + i]) end
		for version, blend in ipairs(versions) do
			local destination = pixels_of(destination_words)
			blend(destination, destination_first, pixels_of(source_words), source_first, count)
			check_pixels(destination, expected, "version " .. version .. ", trial " .. trial)
		end
	end
end

function T.a_color_through_a_mask_writes_what_is_computed_by_hand()
	local versions = color_through_mask_versions()
	-- Each byte of a mask with each of some alphas, and then random ones.
	local all_mask_bytes, gray_words = {}, {}
	for i = 1, 256 do all_mask_bytes[i], gray_words[i] = i - 1, 0xff808080 end
	for version, blend in ipairs(versions) do
		for _, alpha in ipairs({ 0, 1, 127, 128, 254, 255 }) do
			local destination, color = pixels_of(gray_words), alpha * 16777216 + 0x1040ff
			blend(destination, 0, bytes_of(all_mask_bytes), 0, 256, color)
			for i = 1, 256 do eq(destination:get(i - 1), mix_color_by_hand(0xff808080, i - 1, color), "version " .. version .. ", alpha " .. alpha .. ", byte " .. i - 1) end
		end
	end
	for trial = 1, 3000 do
		local count, destination_first, mask_first, color = random(0, 19), random(0, 3), random(0, 5), random_word()
		local destination_words, mask_bytes = random_words(destination_first + count + random(0, 3)), random_mask_bytes(mask_first + count)
		local expected = { unpack(destination_words) }
		for i = 1, count do expected[destination_first + i] = mix_color_by_hand(destination_words[destination_first + i], mask_bytes[mask_first + i], color) end
		for version, blend in ipairs(versions) do
			local destination = pixels_of(destination_words)
			blend(destination, destination_first, bytes_of(mask_bytes), mask_first, count, color)
			check_pixels(destination, expected, "version " .. version .. ", trial " .. trial)
		end
	end
end

-- An expression of at most `depth` levels, which may use `shared` again. create_input(): an input besides the destination's pixel.
local function random_expression(shared, depth, create_input)
	local choice = depth <= 1 and random(1, 4) or random(1, 11)
	local made
	if choice == 1 then made = pixel_expressions.destination_pixel()
	elseif choice == 2 then made = create_input()
	elseif choice == 3 then made = pixel_expressions.constant_pixel_word(random_word())
	elseif choice == 4 then made = shared[random(1, #shared)] or create_input()
	elseif choice == 5 then made = pixel_expressions.shift_bits_right(random_expression(shared, depth - 1, create_input), random(0, 31))
	else
		local left = random_expression(shared, depth - 1, create_input)
		local right = random(1, 5) == 1 and left or random_expression(shared, depth - 1, create_input)
		if choice == 6 then made = pixel_expressions.bitwise_and(left, right)
		elseif choice == 7 then made = pixel_expressions.bitwise_or(left, right)
		elseif choice == 8 then made = pixel_expressions.bitwise_exclusive_or(left, right)
		elseif choice == 9 or choice == 10 then made = pixel_expressions.add_32_bit_words(left, right)
		else
			made = pixel_expressions.multiply_16_bit_halves_by_byte(pixel_expressions.bitwise_and(left, pixel_expressions.constant_pixel_word(0x00ff00ff)),
				pixel_expressions.bitwise_and(right, pixel_expressions.constant_pixel_word(0xff)))
		end
	end
	shared[#shared + 1] = made
	return made
end

function T.random_operations_give_the_same_pixels_in_both_versions()
	if not sse2 then return end
	local compiled = 0
	for number = 1, 1500 do
		local expression = random_expression({}, random(1, 6), pixel_expressions.source_pixel)
		local accepted, plain_run = pcall(plain.compile_pixel_row_operation, expression)
		if accepted then
			compiled = compiled + 1
			local sse2_run = sse2.compile_pixel_row_operation(expression)
			local count = random(0, 13)
			local destination_words, source_words = random_words(count), random_words(count)
			local source = pixels_of(source_words)
			local by_plain, by_sse2 = pixels_of(destination_words), pixels_of(destination_words)
			plain_run(by_plain, 0, source, 0, count)
			sse2_run(by_sse2, 0, source, 0, count)
			for i = 0, count - 1 do eq(by_sse2:get(i), by_plain:get(i), "operation " .. number .. ", pixel " .. i) end
		else
			eq(message_of(sse2.compile_pixel_row_operation, expression), (plain_run:gsub("^.-:%d+: ", "")))
		end
	end
	assert(compiled > 1000, compiled)
end

function T.random_operations_with_a_mask_give_the_same_pixels_in_both_versions()
	if not sse2 then return end
	local compiled = 0
	local function create_mask_input() return random(1, 2) == 1 and pixel_expressions.mask_byte() or pixel_expressions.call_parameter_word() end
	for number = 1, 1500 do
		local expression = random_expression({}, random(1, 6), create_mask_input)
		local accepted, plain_run = pcall(plain.compile_masked_pixel_row_operation, expression)
		if accepted then
			compiled = compiled + 1
			local sse2_run = sse2.compile_masked_pixel_row_operation(expression)
			local count, call_parameter_word = random(0, 13), random_word()
			local destination_words, mask = random_words(count), bytes_of(random_mask_bytes(count))
			local by_plain, by_sse2 = pixels_of(destination_words), pixels_of(destination_words)
			plain_run(by_plain, 0, mask, 0, count, call_parameter_word)
			sse2_run(by_sse2, 0, mask, 0, count, call_parameter_word)
			for i = 0, count - 1 do eq(by_sse2:get(i), by_plain:get(i), "operation " .. number .. ", pixel " .. i) end
		else
			eq(message_of(sse2.compile_masked_pixel_row_operation, expression), (plain_run:gsub("^.-:%d+: ", "")))
		end
	end
	assert(compiled > 1000, compiled)
end

function T.nothing_outside_of_the_pixels_is_read_or_written()
	local destinations, sources = support.create_pixels_between_guard_pages(), support.create_pixels_between_guard_pages()
	local function find(pixels)
		if pixels.belongs_to == "destination" then return destinations.find_uint32_memory_address(pixels) end
		return sources.find_uint32_memory_address(pixels)
	end
	local guarded_plain, guarded_sse2 = support.vector_operation_compilers({ find_uint32_memory_address = find, find_bytes_memory_address = sources.find_bytes_memory_address })
	for _, compiler in ipairs({ guarded_plain, guarded_sse2 }) do
		local blend = premultiplied_source_over_blending.compile_premultiplied_source_over_blending(compiler)
		for count = 0, 17 do
			for _, is_at_end in ipairs({ false, true }) do
				local destination = destinations.place_pixels(random_words(count), is_at_end)
				destination.belongs_to = "destination"
				local source = sources.place_pixels(random_words(count), is_at_end)
				blend(destination, 0, source, 0, count)
				-- One pixel more than there is in either memory is refused.
				message_of(blend, destination, 0, source, 0, count + 1)
				message_of(blend, destination, 1, source, 0, count)
				message_of(blend, destination, 0, source, 1, count)
				local blend_color_through_mask = generated_pixel_row_blender.create_generated_pixel_row_blender(compiler).blend_color_through_mask
				local mask = sources.place_mask_bytes(random_mask_bytes(count), is_at_end)
				blend_color_through_mask(destination, 0, mask, 0, count, 0xff102030)
				message_of(blend_color_through_mask, destination, 0, mask, 0, count + 1, 0xff102030)
				message_of(blend_color_through_mask, destination, 1, mask, 0, count, 0xff102030)
				message_of(blend_color_through_mask, destination, 0, mask, 1, count, 0xff102030)
			end
		end
	end
end

local function expect_same_error_messages_from_versions(versions, calls, argument_count)
	for number, call in ipairs(calls) do
		local message = message_of(versions[1], unpack(call, 1, argument_count))
		if versions[2] then eq(message_of(versions[2], unpack(call, 1, argument_count)), message, "call " .. number) end
	end
end

function T.wrong_calls_are_refused_the_same_way_by_both_versions()
	local versions = source_over_versions()
	local destination, source = memory.UInt32s(8), memory.UInt32s(4)
	local read_only = bind.memory.Bytes(16)
	local calls = {
		{ destination, 0, source, 0, 5 }, { destination, 5, source, 0, 4 }, { destination, -1, source, 0, 1 }, { destination, 0, source, -1, 1 },
		{ destination, 0.5, source, 0, 1 }, { destination, 0, source, 0, -1 }, { destination, 0, source, 0, 1.5 }, { destination, 0, source, 0, 0 / 0 },
		{ destination, 0 / 0, source, 0, 1 }, { destination, 0, source, math.huge, 1 }, { destination, 0, source, 0, "1" }, { destination, "0", source, 0, 1 },
		{ read_only, 0, source, 0, 1 }, { destination, 0, read_only, 0, 1 }, { {}, 0, source, 0, 1 }, { destination, 0, false, 0, 1 },
		{ memory.Int32s(4), 0, source, 0, 1 }, { destination, 0, destination, 0, 1 }, { destination, 0, destination, 3, 4 }, { destination, 3, destination, 0, 4 },
		{ destination:subarray(0, 8), 2, destination, 0, 4 },
	}
	expect_same_error_messages_from_versions(versions, calls, 5)
	-- Parts of one memory that don't overlap are fine.
	for _, blend in ipairs(versions) do
		blend(destination, 0, destination, 4, 4)
		blend(destination, 0, source, 0, 0)
	end
end

function T.wrong_calls_with_a_mask_are_refused_the_same_way_by_both_versions()
	local versions = color_through_mask_versions()
	local destination, mask = memory.UInt32s(8), memory.Bytes(4)
	local calls = {
		{ destination, 0, mask, 0, 5, 0 }, { destination, 5, mask, 0, 4, 0 }, { destination, -1, mask, 0, 1, 0 }, { destination, 0, mask, -1, 1, 0 }, { destination, 0, mask, 0.5, 1, 0 },
		{ destination, 0, mask, 0, 1.5, 0 }, { destination, 0, mask, 0, 0 / 0, 0 }, { destination, 0, mask, 0, 1 }, { destination, 0, mask, 0, 1, "1" }, { destination, 0, mask, 0, 1, -1 },
		{ destination, 0, mask, 0, 1, 0.5 }, { destination, 0, mask, 0, 1, 2 ^ 32 }, { destination, 0, mask, 0, 1, 0 / 0 }, { mask, 0, mask, 0, 1, 0 }, { destination, 0, destination, 0, 1, 0 },
		{ destination, 0, {}, 0, 1, 0 }, { destination, 0, destination:bytes(), 16, 4, 0 }, { destination:subarray(0, 4), 0, destination:bytes(), 16, 4, 0 },
	}
	expect_same_error_messages_from_versions(versions, calls, 6)
	for _, blend in ipairs(versions) do blend(destination, 8, mask, 4, 0, 0) end
end

function T.an_operation_only_has_the_inputs_that_its_function_is_called_with()
	for _, compiler in ipairs({ plain, sse2 }) do
		for _, input in ipairs({ pixel_expressions.mask_byte(), pixel_expressions.call_parameter_word() }) do
			assert(message_of(compiler.compile_pixel_row_operation, input):find("an operation with source_pixels has no", 1, true))
		end
		assert(message_of(compiler.compile_masked_pixel_row_operation, pixel_expressions.source_pixel()):find("an operation with mask_bytes has no source_pixel", 1, true))
	end
end

function T.expressions_that_could_differ_between_the_versions_are_refused()
	local destination = pixel_expressions.destination_pixel()
	local constant = pixel_expressions.constant_pixel_word
	local function refused(text, expression)
		for _, compiler in ipairs({ plain, sse2 }) do
			local message = message_of(compiler.compile_pixel_row_operation, expression)
			assert(message:find(text, 1, true), "expected: " .. text .. ", got: " .. message)
		end
	end
	refused("bits that aren't allowed", pixel_expressions.multiply_16_bit_halves_by_byte(destination, constant(1)))
	refused("bits that aren't allowed", pixel_expressions.multiply_16_bit_halves_by_byte(constant(0x00ff00ff), constant(256)))
	refused("a constant", constant(0.5))
	refused("a constant", constant(2 ^ 32))
	refused("a constant", constant(-1))
	refused("of a shift", pixel_expressions.shift_bits_right(destination, 32))
	local self_containing = pixel_expressions.bitwise_and(destination, destination)
	self_containing.left_operand_expression = self_containing
	refused("part of itself", self_containing)
	local deep = destination
	local held = {}
	for i = 1, 20 do held[i] = pixel_expressions.shift_bits_right(destination, i) end
	for i = 1, 20 do deep = pixel_expressions.bitwise_or(deep, held[i]) end
	for i = 1, 20 do deep = pixel_expressions.bitwise_exclusive_or(deep, held[i]) end
	refused("values at once", deep)
end

function T.no_memory_is_writable_and_executable()
	if not sse2 then return end
	local blend = premultiplied_source_over_blending.compile_premultiplied_source_over_blending(sse2)
	blend(memory.UInt32s(1), 0, memory.UInt32s(1), 0, 1)
	local executable = 0
	for line in support.read("/proc/self/maps"):gmatch("[^\n]+") do
		local permissions = line:match("^%S+ (%S+)")
		assert(not permissions:find("wx", 1, true), "writable and executable: " .. line)
		if permissions:find("x", 1, true) then executable = executable + 1 end
	end
	assert(executable > 0)
end

return T
