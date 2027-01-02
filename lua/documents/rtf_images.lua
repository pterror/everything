-- Reads the images in RTF files (RTF 1.9.1, "Pictures"): JPEG, PNG, bitmaps, and Windows metafiles that only consist of a bitmap, as
-- WordPad writes them.
local M = {}

local byte, char, floor = string.byte, string.char, math.floor

-- The bytes of an RTF file that contain the image, or a part of it. The first byte is 0, and image_end_byte is exclusive.
--: RtfImageDataRange = { first_image_byte = Number, image_end_byte = Number, is_hexadecimal = Boolean }
-- rtf_image_kind: The control word that names the format, such as "pngblip".
--: RtfImage = { rtf_image_kind = String, image_data_ranges = List(RtfImageDataRange) }

local CHUNK_BYTE_COUNT = 2 ^ 16
local byte_by_hexadecimal_digits = {} --: is(byte_by_hexadecimal_digits, Map(String, String))
for byte_value = 0, 255 do
	local digits = ("%02x"):format(byte_value)
	local first_digit, second_digit = digits:sub(1, 1), digits:sub(2, 2)
	for _, spelling in ipairs({ digits, digits:upper(), first_digit .. second_digit:upper(), first_digit:upper() .. second_digit }) do byte_by_hexadecimal_digits[spelling] = char(byte_value) end
end

-- pause: Called between chunks.
local function read_image_data(rtf_content, image, pause)
	--: is(rtf_content, String); is(image, RtfImage); is(pause, Function({}, {}))
	--: returns(String)
	local chunks, unpaired_digit = {}, "" --: is(chunks, List(String)); is(unpaired_digit, String)
	for _, data_range in ipairs(image.image_data_ranges) do
		if not data_range.is_hexadecimal then chunks[#chunks + 1] = rtf_content:sub(data_range.first_image_byte + 1, data_range.image_end_byte) continue end
		for chunk_start_byte = data_range.first_image_byte, data_range.image_end_byte - 1, CHUNK_BYTE_COUNT do
			local digits = unpaired_digit .. rtf_content:sub(chunk_start_byte + 1, math.min(chunk_start_byte + CHUNK_BYTE_COUNT, data_range.image_end_byte)):gsub("%X+", "")
			local paired_digit_count = #digits - #digits % 2
			unpaired_digit = digits:sub(paired_digit_count + 1)
			chunks[#chunks + 1] = digits:sub(1, paired_digit_count):gsub("%x%x", byte_by_hexadecimal_digits)
			pause()
		end
	end
	return table.concat(chunks)
end

local function read_uint16(bytes, offset)
	--: is(bytes, String); is(offset, Number)
	--: returns(Number)
	local a, b = byte(bytes, offset + 1, offset + 2)
	return (a or 0) + (b or 0) * 256
end
local function read_uint32(bytes, offset)
	--: is(bytes, String); is(offset, Number)
	--: returns(Number)
	return read_uint16(bytes, offset) + read_uint16(bytes, offset + 2) * 65536
end
local function encode_uint32(value)
	--: is(value, Number)
	--: returns(String)
	return char(value % 256, floor(value / 256) % 256, floor(value / 65536) % 256, floor(value / 16777216) % 256)
end

-- Returns the content of a BMP file with this device-independent bitmap, or nil if its header is invalid.
-- https://learn.microsoft.com/en-us/windows/win32/gdi/bitmap-storage
function M.bmp_file_from_device_independent_bitmap(bitmap)
	--: is(bitmap, String)
	--: returns(Optional(String))
	local header_size = read_uint32(bitmap, 0)
	if header_size ~= 12 and header_size < 40 or header_size > #bitmap then return nil end
	local bits_per_pixel, palette_size = read_uint16(bitmap, header_size == 12 and 10 or 14), 0
	if header_size == 12 then palette_size = bits_per_pixel <= 8 and 2 ^ bits_per_pixel * 3 or 0
	else
		local compression, used_color_count = read_uint32(bitmap, 16), read_uint32(bitmap, 32)
		if used_color_count == 0 and bits_per_pixel <= 8 then used_color_count = 2 ^ bits_per_pixel end
		-- BI_BITFIELDS has three color masks after the oldest header. Later headers contain them.
		palette_size = used_color_count * 4 + (compression == 3 and header_size == 40 and 12 or 0)
	end
	local pixel_offset = 14 + header_size + palette_size
	if pixel_offset >= 14 + #bitmap then return nil end
	return "BM" .. encode_uint32(14 + #bitmap) .. "\0\0\0\0" .. encode_uint32(pixel_offset) .. bitmap
end

-- Where the bitmap is in the records that draw one: [MS-WMF] 2.3.1.
local BITMAP_OFFSET_BY_WMF_FUNCTION = { [0x0F43] = 28, [0x0B41] = 26, [0x0940] = 22, [0x0D33] = 24 } --: is(BITMAP_OFFSET_BY_WMF_FUNCTION, Map(Number, Number))
-- Records that only change the state, and the last one: [MS-WMF] 2.1.1.1.
local WMF_STATE_FUNCTIONS = { [0x0000] = true, [0x001E] = true, [0x0035] = true, [0x0102] = true, [0x0103] = true, [0x0104] = true, [0x0105] = true, [0x0106] = true, [0x0107] = true, [0x0108] = true, [0x0127] = true, [0x012D] = true, [0x012E] = true,
	[0x0142] = true, [0x0149] = true, [0x01F0] = true, [0x0201] = true, [0x0209] = true, [0x020A] = true, [0x020B] = true, [0x020C] = true, [0x020D] = true, [0x020E] = true, [0x020F] = true, [0x0211] = true, [0x0231] = true, [0x0234] = true, [0x02FA] = true, [0x02FB] = true, [0x02FC] = true,
	[0x0410] = true, [0x0412] = true, [0x0415] = true, [0x0416] = true, [0x0214] = true, [0x0626] = true, [0x00F7] = true, [0x00F8] = true } --: is(WMF_STATE_FUNCTIONS, Map(Number, Boolean))

local function find_bitmap_in_wmf(metafile, pause)
	--: is(metafile, String); is(pause, Function({}, {}))
	--: returns(Optional(String))
	-- Files have an additional header, which images in RTF usually lack.
	local record_offset = (read_uint32(metafile, 0) == 0x9AC6CDD7 and 22 or 0) + 18
	local bitmap = nil --: is(bitmap, Optional(String))
	while record_offset + 6 <= #metafile do
		local record_size, record_function = read_uint32(metafile, record_offset) * 2, read_uint16(metafile, record_offset + 4)
		if record_size < 6 then return nil end
		local bitmap_offset = BITMAP_OFFSET_BY_WMF_FUNCTION[record_function]
		if bitmap_offset and record_size > bitmap_offset + 12 then
			if bitmap then return nil end
			bitmap = metafile:sub(record_offset + bitmap_offset + 1, record_offset + record_size)
		elseif not WMF_STATE_FUNCTIONS[record_function] then return nil end
		if record_function == 0 then break end
		record_offset = record_offset + record_size
		pause()
	end
	return bitmap
end

-- [MS-EMF] 2.1.1: the first record, the last one, and those that only change the state.
local EMF_STATE_RECORD_TYPES = { [1] = true, [9] = true, [10] = true, [11] = true, [12] = true, [13] = true, [14] = true, [16] = true, [17] = true, [18] = true, [19] = true, [20] = true, [21] = true, [22] = true, [23] = true, [24] = true, [25] = true, [27] = true,
	[30] = true, [31] = true, [32] = true, [33] = true, [34] = true, [35] = true, [36] = true, [37] = true, [38] = true, [39] = true, [40] = true, [58] = true, [67] = true, [75] = true, [82] = true, [95] = true, [98] = true, [115] = true } --: is(EMF_STATE_RECORD_TYPES, Map(Number, Boolean))
-- Where the offsets and sizes of the bitmap's header and pixels are in EMR_BITBLT, EMR_STRETCHBLT and EMR_STRETCHDIBITS.
local BITMAP_LOCATION_OFFSET_BY_EMF_RECORD_TYPE = { [76] = 84, [77] = 84, [81] = 48 } --: is(BITMAP_LOCATION_OFFSET_BY_EMF_RECORD_TYPE, Map(Number, Number))

local function find_bitmap_in_emf(metafile, pause)
	--: is(metafile, String); is(pause, Function({}, {}))
	--: returns(Optional(String))
	local record_offset, bitmap = 0, nil --: is(bitmap, Optional(String))
	while record_offset + 8 <= #metafile do
		local record_type, record_size = read_uint32(metafile, record_offset), read_uint32(metafile, record_offset + 4)
		if record_size < 8 then return nil end
		local location_offset = BITMAP_LOCATION_OFFSET_BY_EMF_RECORD_TYPE[record_type]
		if location_offset then
			local location = record_offset + location_offset
			local header_offset, header_size, pixel_offset, pixel_size = read_uint32(metafile, location), read_uint32(metafile, location + 4), read_uint32(metafile, location + 8), read_uint32(metafile, location + 12)
			if header_size > 0 and pixel_size > 0 then
				if bitmap then return nil end
				bitmap = metafile:sub(record_offset + header_offset + 1, record_offset + header_offset + header_size) .. metafile:sub(record_offset + pixel_offset + 1, record_offset + pixel_offset + pixel_size)
			end
		elseif not EMF_STATE_RECORD_TYPES[record_type] then return nil end
		if record_type == 14 then break end
		record_offset = record_offset + record_size
		pause()
	end
	return bitmap
end

-- Whether decode_image_file reads each image of this kind. Of metafiles, it only reads some.
function M.is_image_kind_supported(rtf_image_kind)
	--: is(rtf_image_kind, String)
	--: returns(Boolean)
	return rtf_image_kind == "pngblip" or rtf_image_kind == "jpegblip" or rtf_image_kind == "dibitmap"
end

-- Returns the image as a PNG, JPEG or BMP file, or nil if it can't be converted to one.
function M.decode_image_file(rtf_content, image, pause)
	--: is(rtf_content, String); is(image, RtfImage); is(pause, Function({}, {}))
	--: returns(Optional(String))
	local image_data, kind = read_image_data(rtf_content, image, pause), image.rtf_image_kind
	if kind == "pngblip" or kind == "jpegblip" then return image_data end
	local bitmap = nil --: is(bitmap, Optional(String))
	if kind == "dibitmap" then bitmap = image_data elseif kind == "wmetafile" then bitmap = find_bitmap_in_wmf(image_data, pause) elseif kind == "emfblip" then bitmap = find_bitmap_in_emf(image_data, pause) end
	return bitmap and M.bmp_file_from_device_independent_bitmap(bitmap) or nil
end

return M
