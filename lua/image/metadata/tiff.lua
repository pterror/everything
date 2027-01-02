-- Reads and changes the structure of TIFF (6.0), which EXIF also uses: directories of tags (IFDs) that point to their values by offset. The
-- meaning of the tags is in image.metadata.exif_tags.
local byte_functions = require("image.metadata.bytes")

local M = {}

local read_unsigned_integer, read_byte_range, bytes_from_unsigned_integer = byte_functions.read_unsigned_integer, byte_functions.read_byte_range, byte_functions.bytes_from_unsigned_integer

-- value_position, entry_position: Positions of the value and of the 12 bytes of the tag's entry in the directory.
--: TiffTag = { tag_number = Number, field_type = Number, value_count = Number, byte_count = Number, value_position = Number, entry_position = Number }
-- name: "Image", "Exif", "GPS", "Interoperability", "Other image", "Thumbnail", or "Page 2" and so on.
-- directory_position: Position of the number of tags.
-- pointing_tag: The tag that points to this directory. nil if the directory is in the main chain.
--: TiffDirectory = { name = String, directory_position = Number, entries_end_position = Number, tags = List(TiffTag), pointing_tag = Optional(TiffTag) }
-- structure_errors: Descriptions of the parts that can't be read.
--: Tiff = { bytes = String, is_little_endian = Boolean, directories = List(TiffDirectory), structure_errors = List(String) }

M.ORIENTATION_TAG = 274

-- Bytes per value, by field type: 1 to 12 are from TIFF 6.0, 13 is the offset of a directory.
local FIELD_TYPE_SIZES = { 1, 1, 2, 4, 8, 1, 1, 2, 4, 8, 4, 8, 4 }
local ASCII, RATIONAL, SRATIONAL = 2, 5, 10
local SIGNED_VALUE_SIZES = { [6] = 1, [8] = 2, [9] = 4, [10] = 4 } --: is(SIGNED_VALUE_SIZES, Map(Number, Number))
local MAX_DIRECTORIES, MAX_TAGS, MAX_VALUES = 64, 1000, 65536
local CHILD_DIRECTORY_NAMES = { [34665] = "Exif", [34853] = "GPS", [40965] = "Interoperability", [330] = "Other image" } --: is(CHILD_DIRECTORY_NAMES, Map(Number, String))
-- The tags for the offsets and the lengths of image data: strips, tiles and JPEG.
local IMAGE_DATA_TAGS = { { 273, 279 }, { 324, 325 }, { 513, 514 } }

-- parse_tiff(s, is_tiff_file): Parses a TIFF file or EXIF data. Raises an error if the header isn't TIFF. Lists errors further inside in
-- structure_errors, and keeps what could be read.
-- is_tiff_file: `s` is a TIFF file, in which each directory of the main chain is an image. In EXIF, the second one is the thumbnail.
function M.parse_tiff(s, is_tiff_file)
	--: is(s, String); is(is_tiff_file, Boolean)
	--: returns(Tiff)
	local signature = s:sub(1, 4)
	if signature ~= "II*\0" and signature ~= "MM\0*" then error((signature:find("^II%+") or signature:find("^MM%z%+")) and "BigTIFF isn't supported" or "it has no TIFF header", 0) end
	local is_little_endian = signature == "II*\0"
	local tiff = { bytes = s, is_little_endian = is_little_endian, directories = {}, structure_errors = {} } --: is(tiff, Tiff)
	local visited_positions = {} --: is(visited_positions, Set(Number))
	local function read_directory(directory_position, name, pointing_tag)
		--: is(directory_position, Number); is(name, String); is(pointing_tag, Optional(TiffTag))
		--: returns(Number)
		-- Damaged and malicious files can have cycles.
		if visited_positions[directory_position] or #tiff.directories >= MAX_DIRECTORIES then return 0 end
		visited_positions[directory_position] = true
		local tag_count = read_unsigned_integer(s, directory_position, 2, is_little_endian)
		if tag_count > MAX_TAGS then error("too many tags", 0) end
		local new_directory = { name = name, directory_position = directory_position, entries_end_position = directory_position + 2 + tag_count * 12, tags = {}, pointing_tag = pointing_tag } --: is(new_directory, TiffDirectory)
		local directories, directory_index = tiff.directories, #tiff.directories + 1
		directories[directory_index] = new_directory
		local directory = directories[directory_index]
		for i = 0, tag_count - 1 do
			local entry_position = directory_position + 2 + i * 12
			local field_type, value_count = read_unsigned_integer(s, entry_position + 2, 2, is_little_endian), read_unsigned_integer(s, entry_position + 4, 4, is_little_endian)
			local byte_count = (FIELD_TYPE_SIZES[field_type] or 0) * value_count
			local tag = { tag_number = read_unsigned_integer(s, entry_position, 2, is_little_endian), field_type = field_type, value_count = value_count, byte_count = byte_count, value_position = entry_position + 8, entry_position = entry_position } --: is(tag, TiffTag)
			if byte_count > 4 then tag.value_position = read_unsigned_integer(s, entry_position + 8, 4, is_little_endian) + 1 end
			if tag.value_position + byte_count - 1 > #s then tiff.structure_errors[#tiff.structure_errors + 1] = "Tag " .. tag.tag_number .. " (" .. name .. "): its value is out of bounds" else directory.tags[#directory.tags + 1] = tag end
		end
		for _, tag in ipairs(directory.tags) do
			local child_name = CHILD_DIRECTORY_NAMES[tag.tag_number]
			if child_name and (tag.field_type == 4 or tag.field_type == 13) then
				for i = 0, math.min(tag.value_count, MAX_DIRECTORIES) - 1 do
					local worked, error_message = pcall(function() read_directory(read_unsigned_integer(s, tag.value_position + i * 4, 4, is_little_endian) + 1, child_name, tag) end)
					if not worked then tiff.structure_errors[#tiff.structure_errors + 1] = child_name .. ": " .. error_message end
				end
			end
		end
		return directory.entries_end_position + 3 <= #s and read_unsigned_integer(s, directory.entries_end_position, 4, is_little_endian) or 0
	end
	local next_offset, directory_index = read_unsigned_integer(s, 5, 4, is_little_endian), 1
	while next_offset > 0 and directory_index <= MAX_DIRECTORIES do
		local directory_position, name = next_offset + 1, directory_index == 1 and "Image" or not is_tiff_file and "Thumbnail" or "Page " .. directory_index
		local worked, next_ = pcall(function() return read_directory(directory_position, name, nil) end)
		if not worked then tiff.structure_errors[#tiff.structure_errors + 1] = name .. ": " .. next_ end
		next_offset, directory_index = worked and next_ or 0, directory_index + 1
	end
	return tiff
end

-- find_tag(tiff, directory_name, tag_number): Returns the tag from the first directory with this name, or nil.
function M.find_tag(tiff, directory_name, tag_number)
	--: is(tiff, Tiff); is(directory_name, String); is(tag_number, Number)
	--: returns(Optional(TiffTag))
	for _, directory in ipairs(tiff.directories) do
		if directory.name == directory_name then
			for _, tag in ipairs(directory.tags) do if tag.tag_number == tag_number then return tag end end
			return nil
		end
	end
	return nil
end

-- read_integers(tiff, tag): Returns the values as integers. Fractions become numerators and denominators in turn.
local function read_integers(tiff, tag)
	--: is(tiff, Tiff); is(tag, TiffTag)
	--: returns(List(Number))
	local integers, integer_size, signed_size = {}, tag.field_type == RATIONAL and 4 or tag.field_type == SRATIONAL and 4 or FIELD_TYPE_SIZES[tag.field_type] or 1, SIGNED_VALUE_SIZES[tag.field_type]
	--: is(integers, List(Number))
	for i = 0, math.min(math.floor(tag.byte_count / integer_size), MAX_VALUES) - 1 do
		local value = read_unsigned_integer(tiff.bytes, tag.value_position + i * integer_size, integer_size, tiff.is_little_endian)
		if signed_size and value >= 2 ^ (signed_size * 8 - 1) then value = value - 2 ^ (signed_size * 8) end
		integers[i + 1] = value
	end
	return integers
end

local function float_from_bits(bits, exponent_bits, fraction_bits)
	--: is(bits, Number); is(exponent_bits, Number); is(fraction_bits, Number)
	--: returns(Number)
	local fraction = bits % 2 ^ fraction_bits
	local exponent = math.floor(bits / 2 ^ fraction_bits) % 2 ^ exponent_bits
	local sign, bias = bits >= 2 ^ (exponent_bits + fraction_bits) and -1 or 1, 2 ^ (exponent_bits - 1) - 1
	if exponent == 2 ^ exponent_bits - 1 then return 0 end
	if exponent == 0 then return sign * fraction * 2 ^ (1 - bias - fraction_bits) end
	return sign * (1 + fraction / 2 ^ fraction_bits) * 2 ^ (exponent - bias)
end

-- Returns the Orientation in the TIFF bytes of an Exif block, or 1 if there is none. Can be outside of 1 to 8. Raises an error if the bytes
-- can't be read.
function M.read_orientation_from_tiff_bytes(tiff_bytes)
	--: is(tiff_bytes, String)
	--: returns(Number)
	local tiff = M.parse_tiff(tiff_bytes, false)
	local tag = M.find_tag(tiff, "Image", M.ORIENTATION_TAG)
	return tag and M.read_numbers(tiff, tag)[1] or 1
end

-- read_numbers(tiff, tag): Returns the values as numbers. A fraction with the denominator 0 becomes 0.
function M.read_numbers(tiff, tag)
	--: is(tiff, Tiff); is(tag, TiffTag)
	--: returns(List(Number))
	local values = {} --: is(values, List(Number))
	-- As an integer, 64 bits don't fit into a Number, so a double is read in halves.
	if tag.field_type == 12 then
		for i = 0, math.min(tag.value_count, MAX_VALUES) - 1 do
			local high_position, low_position = tag.value_position + i * 8 + (tiff.is_little_endian and 4 or 0), tag.value_position + i * 8 + (tiff.is_little_endian and 0 or 4)
			local high, low = read_unsigned_integer(tiff.bytes, high_position, 4, tiff.is_little_endian), read_unsigned_integer(tiff.bytes, low_position, 4, tiff.is_little_endian)
			local sign, exponent = high >= 2 ^ 31 and -1 or 1, math.floor(high / 2 ^ 20) % 2048
			values[i + 1] = (exponent == 0 or exponent == 2047) and 0 or sign * (1 + (high % 2 ^ 20 * 2 ^ 32 + low) / 2 ^ 52) * 2 ^ (exponent - 1023)
		end
		return values
	end
	values = read_integers(tiff, tag)
	if tag.field_type == 11 then
		for i, bits in ipairs(values) do values[i] = float_from_bits(bits, 8, 23) end
	elseif tag.field_type == RATIONAL or tag.field_type == SRATIONAL then
		local quotients = {} --: is(quotients, List(Number))
		for i = 1, #values - 1, 2 do
			local numerator, denominator = values[i] or 0, values[i + 1] or 0
			quotients[#quotients + 1] = denominator == 0 and 0 or numerator / denominator
		end
		return quotients
	end
	return values
end

-- read_text(tiff, tag): Returns the bytes of the value. For the field type ASCII, only up to the first zero byte.
function M.read_text(tiff, tag)
	--: is(tiff, Tiff); is(tag, TiffTag)
	--: returns(String)
	local s = read_byte_range(tiff.bytes, tag.value_position, tag.byte_count)
	return tag.field_type == ASCII and (s:match("^%Z*") or "") or s
end

--: ByteRange = { start_position = Number, end_position = Number }

-- create_removal_patches(tiff, should_remove): Returns patches that remove the tags for which should_remove(directory, tag) returns true,
-- and overwrite their values with zeros. This includes all tags of directories that only a removed tag points to. All other offsets stay
-- valid. Raises an error if a removed value overlaps with something that is kept.
function M.create_removal_patches(tiff, should_remove)
	--: is(tiff, Tiff); is(should_remove, Function({ TiffDirectory, TiffTag }, { Boolean }))
	--: returns(List(byte_functions.BytePatch))
	local s, is_little_endian, patches, removed_ranges, kept_ranges = tiff.bytes, tiff.is_little_endian, {}, {}, {}
	--: is(patches, List(byte_functions.BytePatch)); is(removed_ranges, List(ByteRange)); is(kept_ranges, List(ByteRange))
	local removed_tags = {} --: is(removed_tags, Set(TiffTag))
	local function add_range(ranges, start_position, byte_count)
		--: is(ranges, List(ByteRange)); is(start_position, Number); is(byte_count, Number)
		--: returns()
		if byte_count > 0 and start_position >= 1 and start_position + byte_count - 1 <= #s then ranges[#ranges + 1] = { start_position = start_position, end_position = start_position + byte_count - 1 } end
	end
	-- The offset of the next directory in the main chain, after empty directories are taken out of it.
	local empty_directories, next_offsets, last_kept_directory = {}, {}, nil --: is(empty_directories, Set(TiffDirectory)); is(next_offsets, Map(TiffDirectory, String)); is(last_kept_directory, Optional(TiffDirectory))
	for i, directory in ipairs(tiff.directories) do
		if directory.pointing_tag then continue end
		local is_empty = i > 1
		for _, tag in ipairs(directory.tags) do is_empty = is_empty and should_remove(directory, tag) end
		local next_offset = s:sub(directory.entries_end_position, directory.entries_end_position + 3)
		if is_empty then empty_directories[directory] = true else last_kept_directory = directory end
		if last_kept_directory then next_offsets[last_kept_directory] = next_offset end
	end
	for _, directory in ipairs(tiff.directories) do
		local pointing_tag, kept_entries = directory.pointing_tag, {} --: is(kept_entries, List(String))
		local is_removed = empty_directories[directory] == true or pointing_tag ~= nil and removed_tags[pointing_tag] == true
		for _, tag in ipairs(directory.tags) do
			if is_removed or should_remove(directory, tag) then
				removed_tags[tag] = true
				if tag.byte_count > 4 then add_range(removed_ranges, tag.value_position, tag.byte_count) end
			else
				kept_entries[#kept_entries + 1] = read_byte_range(s, tag.entry_position, 12)
				if tag.byte_count > 4 then add_range(kept_ranges, tag.value_position, tag.byte_count) end
			end
		end
		for _, pair in ipairs(IMAGE_DATA_TAGS) do
			local offsets_tag, lengths_tag = nil, nil --: is(offsets_tag, Optional(TiffTag)); is(lengths_tag, Optional(TiffTag))
			for _, tag in ipairs(directory.tags) do if tag.tag_number == pair[1] then offsets_tag = tag elseif tag.tag_number == pair[2] then lengths_tag = tag end end
			if offsets_tag and lengths_tag then
				local offsets, lengths = read_integers(tiff, offsets_tag), read_integers(tiff, lengths_tag)
				for i, offset in ipairs(offsets) do add_range(removed_tags[offsets_tag] and removed_ranges or kept_ranges, offset + 1, lengths[i] or 0) end
			end
		end
		local directory_size = directory.entries_end_position - directory.directory_position
		if is_removed then add_range(removed_ranges, directory.directory_position, directory_size + 4) else
			add_range(kept_ranges, directory.directory_position, directory_size)
			local new_bytes = bytes_from_unsigned_integer(#kept_entries, 2, is_little_endian) .. table.concat(kept_entries)
			local old_next_offset = s:sub(directory.entries_end_position, directory.entries_end_position + 3)
			local new_next_offset = next_offsets[directory] or old_next_offset
			if #new_bytes < directory_size or new_next_offset ~= old_next_offset then
				new_bytes = new_bytes .. new_next_offset
				patches[#patches + 1] = { start_position = directory.directory_position, replacement_bytes = new_bytes .. ("\0"):rep(directory_size + #new_next_offset - #new_bytes) }
			end
		end
	end
	local function is_before(a, b)
		--: is(a, ByteRange); is(b, ByteRange)
		--: returns(Boolean)
		return a.start_position < b.start_position
	end
	table.sort(removed_ranges, is_before)
	table.sort(kept_ranges, is_before)
	local next_kept, max_kept_end_position = 1, 0
	for _, range in ipairs(removed_ranges) do
		while kept_ranges[next_kept] and kept_ranges[next_kept].start_position <= range.end_position do
			max_kept_end_position = math.max(max_kept_end_position, kept_ranges[next_kept].end_position)
			next_kept = next_kept + 1
		end
		if max_kept_end_position >= range.start_position then error("metadata and image data overlap", 0) end
		patches[#patches + 1] = { start_position = range.start_position, replacement_bytes = ("\0"):rep(range.end_position - range.start_position + 1) }
	end
	return patches
end

-- create_orientation_exif(orientation): Returns EXIF data that contains only this orientation.
function M.create_orientation_exif(orientation)
	--: is(orientation, Number)
	--: returns(String)
	return "MM\0*\0\0\0\8\0\1" .. bytes_from_unsigned_integer(M.ORIENTATION_TAG, 2, false) .. "\0\3\0\0\0\1" .. bytes_from_unsigned_integer(orientation, 2, false) .. "\0\0\0\0\0\0"
end

return M
