-- The Lua source of a generated function on rows of pixels. Both compilers generate it here, so that they accept the same calls
-- and raise the same errors. The source is only made of text from these files and of numbers that pixel_expression_analysis.lua
-- has checked.

local pixel_row_lua_source = {}

local function append_check_of_index(source_lines, index_name, length_name)
	--: is(source_lines, List(String)); is(index_name, String); is(length_name, String)
	--: returns()
	source_lines[#source_lines + 1] = "if type(" .. index_name .. ") ~= 'number' or not (" .. index_name .. " >= 0 and " .. index_name .. " % 1 == 0 and " .. index_name .. " + pixel_count <= " .. length_name .. ") then"
	source_lines[#source_lines + 1] = "error('" .. index_name .. " and pixel_count have to be whole numbers of pixels that are in the memory', 2) end"
end

-- What follows the checks in body_lines can use destination_start_address, source_start_address and pixel_count, which are valid,
-- and pixel_count isn't 0.
local function build_source(handed_over_names, parameter_names, source_address_lines, source_index_name, check_lines, body_lines)
	--: is(handed_over_names, List(String)); is(parameter_names, String); is(source_address_lines, List(String)); is(source_index_name, String); is(check_lines, List(String)); is(body_lines, List(String))
	--: returns(String)
	local source_lines = {
		"return function(" .. table.concat(handed_over_names, ", ") .. ")",
		"local type, error = type, error",
		"return function(" .. parameter_names .. ")",
		"local destination_address, destination_length, is_destination_writable = find_uint32_memory_address(destination_pixels)",
		"if not destination_address then error('destination_pixels has to be a UInt32s memory', 2) end",
		"if not is_destination_writable then error('destination_pixels can only be read', 2) end",
	}
	local function append_lines(lines)
		--: is(lines, List(String))
		--: returns()
		for _, line in ipairs(lines) do source_lines[#source_lines + 1] = line end
	end
	append_lines(source_address_lines)
	-- Machine code gets pixel_count as a signed 32-bit integer.
	append_lines({ "if type(pixel_count) ~= 'number' or not (pixel_count >= 0 and pixel_count <= 2147483647 and pixel_count % 1 == 0) then error('pixel_count has to be a whole number from 0 to 2147483647', 2) end" })
	append_check_of_index(source_lines, "destination_first_index", "destination_length")
	append_check_of_index(source_lines, source_index_name, "source_length")
	append_lines({
		"if pixel_count == 0 then return end",
		"local destination_start_address = destination_address + destination_first_index",
		"local source_start_address = source_address + " .. source_index_name,
	})
	append_lines(check_lines)
	append_lines(body_lines)
	append_lines({ "end", "end" })
	return table.concat(source_lines, "\n")
end

-- A chunk that returns function(handed_over_names...) -> the operation with source pixels. The handed over names have to include
-- find_uint32_memory_address. body_lines: as for build_source.
function pixel_row_lua_source.build_source_with_source_pixels(handed_over_names, body_lines)
	--: is(handed_over_names, List(String)); is(body_lines, List(String))
	--: returns(String)
	return build_source(handed_over_names, "destination_pixels, destination_first_index, source_pixels, source_first_index, pixel_count", {
		"local source_address, source_length = find_uint32_memory_address(source_pixels)",
		"if not source_address then error('source_pixels has to be a UInt32s memory', 2) end",
	}, "source_first_index", {
		"local distance_in_pixels = destination_start_address - source_start_address",
		"if distance_in_pixels < pixel_count and distance_in_pixels > -pixel_count then error('the pixels of the destination and of the source overlap', 2) end",
	}, body_lines)
end

-- The same for the operation with a mask. The handed over names also have to include find_bytes_memory_address. The body can use
-- call_parameter_word as well, and source_start_address is the mask's.
function pixel_row_lua_source.build_source_with_mask(handed_over_names, body_lines)
	--: is(handed_over_names, List(String)); is(body_lines, List(String))
	--: returns(String)
	return build_source(handed_over_names, "destination_pixels, destination_first_index, mask_bytes, mask_first_index, pixel_count, call_parameter_word", {
		"local source_address, source_length, is_mask_in_destination_memory = find_bytes_memory_address(mask_bytes, destination_pixels)",
		"if not source_address then error('mask_bytes has to be a Bytes memory', 2) end",
		"if is_mask_in_destination_memory then error('mask_bytes is in the memory of destination_pixels', 2) end",
		"if type(call_parameter_word) ~= 'number' or not (call_parameter_word >= 0 and call_parameter_word <= 4294967295 and call_parameter_word % 1 == 0) then error('call_parameter_word has to be a whole number from 0 to 4294967295', 2) end",
	}, "mask_first_index", {}, body_lines)
end

return pixel_row_lua_source
