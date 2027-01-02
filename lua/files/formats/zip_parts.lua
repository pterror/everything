-- Encodes the parts of ZIP archives. Section numbers refer to APPNOTE.TXT 6.3.10 of PKWARE.
local days = require("times.days")

local M = {}

-- An entry as the central directory describes it (4.3.12). next_entry_offset: Where the next entry, or the central directory, begins.
--: ZipEntry = { path = String, version_made_by = Number, version_needed_to_extract = Number, general_purpose_flags = Number, compression_method = Number, last_mod_time_and_date = String, crc = Number, compressed_size = Number, uncompressed_size = Number, extra_field = String, comment = String, internal_file_attributes = Number, external_file_attributes = Number, local_header_offset = Number, next_entry_offset = Number }

M.LOCAL_FILE_HEADER_SIGNATURE, M.CENTRAL_DIRECTORY_HEADER_SIGNATURE, M.END_OF_CENTRAL_DIRECTORY_SIGNATURE, M.DATA_DESCRIPTOR_SIGNATURE = "PK\3\4", "PK\1\2", "PK\5\6", "PK\7\8"
M.ZIP64_END_SIGNATURE, M.ZIP64_END_LOCATOR_SIGNATURE = "PK\6\6", "PK\6\7"
M.ZIP64_END_BYTES = 56
M.MAX_UINT16, M.MAX_UINT32 = 65535, 2 ^ 32 - 1
M.STORED, M.DEFLATED = 0, 8
M.HAS_DATA_DESCRIPTOR, M.IS_UTF8 = 8, 0x800
-- 4.4.2: Version 3.0, made on Unix, so the upper 16 bits of the external file attributes are the mode.
M.VERSION_MADE_BY_UNIX = 3 * 256 + 30
-- 4.4.3.2: 2.0 for "deflate" and folders, 4.5 for ZIP64.
M.VERSION_NEEDED, M.VERSION_NEEDED_FOR_ZIP64 = 20, 45
M.S_IFDIR, M.S_IFREG, M.S_IFLNK = 0x4000, 0x8000, 0xA000
-- Larger content gets ZIP64 fields, because it can still grow when it is compressed.
M.ZIP64_SIZE_THRESHOLD = 2 ^ 31
local CENTRAL_DIRECTORY_HEADER_SIGNATURE, END_OF_CENTRAL_DIRECTORY_SIGNATURE, ZIP64_END_SIGNATURE, ZIP64_END_LOCATOR_SIGNATURE, ZIP64_END_BYTES, MAX_UINT16, MAX_UINT32, IS_UTF8, VERSION_MADE_BY_UNIX, VERSION_NEEDED_FOR_ZIP64 = M.CENTRAL_DIRECTORY_HEADER_SIGNATURE, M.END_OF_CENTRAL_DIRECTORY_SIGNATURE, M.ZIP64_END_SIGNATURE, M.ZIP64_END_LOCATOR_SIGNATURE, M.ZIP64_END_BYTES, M.MAX_UINT16, M.MAX_UINT32, M.IS_UTF8, M.VERSION_MADE_BY_UNIX, M.VERSION_NEEDED_FOR_ZIP64

local function uint16_bytes_from_number(value)
	--: is(value, Number)
	--: returns(String)
	return string.char(value % 256, math.floor(value / 256) % 256)
end
M.uint16_bytes_from_number = uint16_bytes_from_number
local function uint32_bytes_from_number(value)
	--: is(value, Number)
	--: returns(String)
	return uint16_bytes_from_number(value % 65536) .. uint16_bytes_from_number(math.floor(value / 65536))
end
M.uint32_bytes_from_number = uint32_bytes_from_number
local function uint64_bytes_from_number(value)
	--: is(value, Number)
	--: returns(String)
	return uint32_bytes_from_number(value % 2 ^ 32) .. uint32_bytes_from_number(math.floor(value / 2 ^ 32))
end
M.uint64_bytes_from_number = uint64_bytes_from_number
-- 4.4.6: The time and date of MS-DOS, which begin in 1980 and have a resolution of two seconds.
function M.dos_time_from_unix_seconds(unix_seconds)
	--: is(unix_seconds, Number)
	--: returns(String)
	local year, month, day = days.date_from_day_number(math.floor(unix_seconds / 86400))
	if year < 1980 then return uint16_bytes_from_number(0) .. uint16_bytes_from_number(33) end
	local second_of_day = math.floor(unix_seconds % 86400)
	return uint16_bytes_from_number(math.floor(second_of_day / 3600) * 2048 + math.floor(second_of_day / 60) % 60 * 32 + math.floor(second_of_day % 60 / 2)) .. uint16_bytes_from_number((year - 1980) * 512 + month * 32 + day)
end
local function is_utf8(text)
	--: is(text, String)
	--: returns(Boolean)
	local remaining_byte_count = 0
	for i = 1, #text do
		local byte = text:byte(i) or 0
		if remaining_byte_count > 0 then
			if byte < 128 or byte >= 192 then return false end
			remaining_byte_count = remaining_byte_count - 1
		elseif byte >= 128 then
			remaining_byte_count = byte >= 240 and byte < 248 and 3 or byte >= 224 and byte < 240 and 2 or byte >= 194 and byte < 224 and 1 or -1
			if remaining_byte_count < 0 then return false end
		end
	end
	return remaining_byte_count == 0
end
function M.utf8_flag_from_path(path)
	--: is(path, String)
	--: returns(Number)
	return is_utf8(path) and path:find("[\128-\255]") and IS_UTF8 or 0
end

function M.encode_central_directory_header(entry, path, local_header_offset)
	--: is(entry, ZipEntry); is(path, String); is(local_header_offset, Number)
	--: returns(String)
	-- 4.5.3: Only the values that do not fit, in this order.
	local zip64_field = (entry.uncompressed_size >= MAX_UINT32 and uint64_bytes_from_number(entry.uncompressed_size) or "") .. (entry.compressed_size >= MAX_UINT32 and uint64_bytes_from_number(entry.compressed_size) or "") .. (local_header_offset >= MAX_UINT32 and uint64_bytes_from_number(local_header_offset) or "")
	local extra_field = (zip64_field ~= "" and "\1\0" .. uint16_bytes_from_number(#zip64_field) .. zip64_field or "") .. entry.extra_field
	return CENTRAL_DIRECTORY_HEADER_SIGNATURE .. uint16_bytes_from_number(entry.version_made_by) .. uint16_bytes_from_number(zip64_field ~= "" and math.max(VERSION_NEEDED_FOR_ZIP64, entry.version_needed_to_extract) or entry.version_needed_to_extract) .. uint16_bytes_from_number(entry.general_purpose_flags) .. uint16_bytes_from_number(entry.compression_method) .. entry.last_mod_time_and_date .. uint32_bytes_from_number(entry.crc)
		.. uint32_bytes_from_number(math.min(entry.compressed_size, MAX_UINT32)) .. uint32_bytes_from_number(math.min(entry.uncompressed_size, MAX_UINT32)) .. uint16_bytes_from_number(#path) .. uint16_bytes_from_number(#extra_field) .. uint16_bytes_from_number(#entry.comment) .. "\0\0" .. uint16_bytes_from_number(entry.internal_file_attributes) .. uint32_bytes_from_number(entry.external_file_attributes)
		.. uint32_bytes_from_number(math.min(local_header_offset, MAX_UINT32)) .. path .. extra_field .. entry.comment
end

-- comment: The comment of the archive, after its length in two bytes.
function M.encode_central_directory_end(entry_count, central_directory, central_directory_offset, comment)
	--: is(entry_count, Number); is(central_directory, String); is(central_directory_offset, Number); is(comment, String)
	--: returns(String)
	local zip64_end = ""
	if entry_count >= MAX_UINT16 or #central_directory >= MAX_UINT32 or central_directory_offset >= MAX_UINT32 then
		zip64_end = ZIP64_END_SIGNATURE .. uint64_bytes_from_number(ZIP64_END_BYTES - 12) .. uint16_bytes_from_number(VERSION_MADE_BY_UNIX) .. uint16_bytes_from_number(VERSION_NEEDED_FOR_ZIP64) .. uint32_bytes_from_number(0) .. uint32_bytes_from_number(0) .. uint64_bytes_from_number(entry_count) .. uint64_bytes_from_number(entry_count) .. uint64_bytes_from_number(#central_directory) .. uint64_bytes_from_number(central_directory_offset) .. ZIP64_END_LOCATOR_SIGNATURE .. uint32_bytes_from_number(0) .. uint64_bytes_from_number(central_directory_offset + #central_directory) .. uint32_bytes_from_number(1)
	end
	return central_directory .. zip64_end .. END_OF_CENTRAL_DIRECTORY_SIGNATURE .. "\0\0\0\0" .. uint16_bytes_from_number(math.min(entry_count, MAX_UINT16)):rep(2) .. uint32_bytes_from_number(math.min(#central_directory, MAX_UINT32)) .. uint32_bytes_from_number(math.min(central_directory_offset, MAX_UINT32)) .. comment
end

return M
