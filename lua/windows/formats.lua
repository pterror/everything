-- Converts data between MIME types, which window.data_exchange uses, and the clipboard formats of Windows.
-- https://learn.microsoft.com/en-us/windows/win32/dataxchg/standard-clipboard-formats
local bit = require("bit")
local utf8 = require("unicode.utf8")
local memories = require("bind.memory")
local buffer_strings = require("windows.buffer_strings")
local win = require("c.win")
local percent_encoding = require("web.percent_encoding")

-- Returns nil if the data can't be converted.
--: FormatConverter = Function({ String }, { Optional(String) })
--: OfferedFormat = { format_id = Number, media_type = String, encode = FormatConverter }
--: AvailableFormat = { format_id = Number, decode = FormatConverter }
--: KnownFormat = { media_type = String, format_id = Number, encode = FormatConverter, decode = FormatConverter }

local CF_DIB, CF_UNICODETEXT, CF_HDROP = 8, 13, 15

local function encode_u16(value) return string.char(value % 256, math.floor(value / 256) % 256) end
local function encode_u32(value) return encode_u16(value % 65536) .. encode_u16(math.floor(value / 65536)) end
local function read_u16(bytes, position)
	--: is(bytes, String); is(position, Number)
	--: returns(Number)
	local low_byte, high_byte = bytes:byte(position, position + 1)
	return (low_byte or 0) + (high_byte or 0) * 256
end
local function read_u32(bytes, position)
	--: is(bytes, String); is(position, Number)
	--: returns(Number)
	return read_u16(bytes, position) + read_u16(bytes, position + 2) * 65536
end

-- Replaces invalid bytes with U+FFFD.
local function utf16_from_utf8(text)
	--: is(text, String)
	--: returns(String)
	local parts, position = {}, 1
	while position <= #text do
		local first_byte = text:byte(position) or 0
		local continuation_byte_count = first_byte < 0x80 and 0 or first_byte >= 0xF0 and first_byte < 0xF8 and 3 or first_byte >= 0xE0 and first_byte < 0xF0 and 2 or first_byte >= 0xC2 and first_byte < 0xE0 and 1 or nil
		local code_point = continuation_byte_count and (continuation_byte_count == 0 and first_byte or bit.band(first_byte, bit.rshift(0x3F, continuation_byte_count))) or 0xFFFD
		local is_valid = continuation_byte_count ~= nil
		for continuation_position = position + 1, position + (continuation_byte_count or 0) do
			local byte = text:byte(continuation_position) or 0
			if byte < 0x80 or byte >= 0xC0 then is_valid = false end
			code_point = code_point * 64 + byte % 64
		end
		if not is_valid then code_point, continuation_byte_count = 0xFFFD, 0 end
		if code_point >= 0x10000 then
			code_point = code_point - 0x10000
			parts[#parts + 1] = encode_u16(0xD800 + math.floor(code_point / 1024)) .. encode_u16(0xDC00 + code_point % 1024)
		else parts[#parts + 1] = encode_u16(code_point) end
		position = position + 1 + (continuation_byte_count or 0)
	end
	return table.concat(parts)
end

-- Stops at the first zero. Returns the text, and the position after that zero.
local function utf8_from_utf16(bytes)
	--: is(bytes, String)
	--: returns(String, Number)
	local parts, position = {}, 1
	while position < #bytes do
		local code_point = read_u16(bytes, position)
		if code_point == 0 then break end
		position = position + 2
		if code_point >= 0xD800 and code_point < 0xE000 then
			local low_surrogate = read_u16(bytes, position)
			if code_point < 0xDC00 and low_surrogate >= 0xDC00 and low_surrogate < 0xE000 then
				code_point, position = 0x10000 + (code_point - 0xD800) * 1024 + low_surrogate - 0xDC00, position + 2
			else code_point = 0xFFFD end
		end
		parts[#parts + 1] = utf8.encode_code_point(code_point)
	end
	return table.concat(parts), position + 2
end

local function copy_unchanged(bytes) return bytes end
--: is(copy_unchanged, FormatConverter)

local function encode_text(text) return utf16_from_utf8((text:gsub("\r\n", "\n"):gsub("\n", "\r\n"))) .. "\0\0" end
--: is(encode_text, FormatConverter)
local function decode_text(bytes) return ((utf8_from_utf16(bytes)):gsub("\r\n", "\n")) end
--: is(decode_text, FormatConverter)

-- https://learn.microsoft.com/en-us/windows/win32/dataxchg/html-clipboard-format. The header contains byte offsets; they have a fixed
-- width of 10 digits here, so that the header's length doesn't depend on them.
local function encode_html(html)
	--: is(html, String)
	local function format_header(html_start, html_end, fragment_start, fragment_end)
		--: is(html_start, Number); is(html_end, Number); is(fragment_start, Number); is(fragment_end, Number)
		--: returns(String)
		return ("Version:0.9\r\nStartHTML:%010d\r\nEndHTML:%010d\r\nStartFragment:%010d\r\nEndFragment:%010d\r\n"):format(html_start, html_end, fragment_start, fragment_end)
	end
	local prefix, suffix = "<html><body>\r\n<!--StartFragment-->", "<!--EndFragment-->\r\n</body></html>"
	local html_start = #format_header(0, 0, 0, 0)
	local fragment_start = html_start + #prefix
	return format_header(html_start, fragment_start + #html + #suffix, fragment_start, fragment_start + #html) .. prefix .. html .. suffix .. "\0"
end
--: is(encode_html, FormatConverter)
local function decode_html(bytes)
	--: is(bytes, String)
	local fragment_start, fragment_end = tonumber(bytes:match("StartFragment:(%d+)") or ""), tonumber(bytes:match("EndFragment:(%d+)") or "")
	if not fragment_start or not fragment_end or fragment_start > fragment_end or fragment_end > #bytes then return nil end
	return bytes:sub(fragment_start + 1, fragment_end)
end
--: is(decode_html, FormatConverter)

-- https://learn.microsoft.com/en-us/windows/win32/api/shlobj_core/ns-shlobj_core-dropfiles. The header has the offset of the paths
-- (pFiles), a point (pt), fNC and fWide. Each path ends with a zero, and the list with another one.
local function encode_file_list(uri_list)
	--: is(uri_list, String)
	local native_paths = {}
	for line in uri_list:gmatch("[^\r\n]+") do
		local path = line:match("^file://localhost(/.*)$") or line:match("^file://(/.*)$")
		if path then
			path = percent_encoding.decode(path)
			native_paths[#native_paths + 1] = utf16_from_utf8((path:gsub("^/UNC/", "//"):gsub("^/(%a:)", "%1"):gsub("/", "\\"))) .. "\0\0"
		elseif line:sub(1, 1) ~= "#" then return nil end
	end
	if #native_paths == 0 then return nil end
	return encode_u32(20) .. encode_u32(0) .. encode_u32(0) .. encode_u32(0) .. encode_u32(1) .. table.concat(native_paths) .. "\0\0"
end
--: is(encode_file_list, FormatConverter)
local function decode_file_list(bytes)
	--: is(bytes, String)
	local position, uri_lines = read_u32(bytes, 1) + 1, {}
	-- fWide is 0: the paths are in an ANSI code page, as programs for Windows 98 wrote them.
	if read_u32(bytes, 17) == 0 then return nil end
	while position < #bytes do
		local native_path, next_position = utf8_from_utf16(bytes:sub(position))
		if native_path == "" then break end
		position = position + next_position - 1
		local path = native_path:gsub("\\", "/"):gsub("^//", "/UNC/"):gsub("^(%a:)", "/%1")
		uri_lines[#uri_lines + 1] = "file://" .. path:gsub("[^%w%-%._~/:]", function(character) return ("%%%02X"):format(character:byte() or 0) end) .. "\r\n"
	end
	return #uri_lines > 0 and table.concat(uri_lines) or nil
end
--: is(decode_file_list, FormatConverter)

-- CF_DIB is a .bmp file without the 14 bytes of its BITMAPFILEHEADER. That header ends with the offset of the pixels, which follow the info
-- header, three color masks (only with a BITMAPINFOHEADER and BI_BITFIELDS), and the palette.
local function encode_bitmap(bytes)
	--: is(bytes, String)
	return bytes:sub(1, 2) == "BM" and bytes:sub(15) or nil
end
--: is(encode_bitmap, FormatConverter)
local function decode_bitmap(bytes)
	--: is(bytes, String)
	if #bytes < 40 then return nil end
	local header_size, bits_per_pixel, compression, palette_size = read_u32(bytes, 1), read_u16(bytes, 15), read_u32(bytes, 17), read_u32(bytes, 33)
	if palette_size == 0 and bits_per_pixel <= 8 then palette_size = 2 ^ bits_per_pixel end
	return "BM" .. encode_u32(14 + #bytes) .. encode_u32(0) .. encode_u32(14 + header_size + (header_size == 40 and compression == 3 and 12 or 0) + 4 * palette_size) .. bytes
end
--: is(decode_bitmap, FormatConverter)

local function decode_url(bytes) return (utf8_from_utf16(bytes)) .. "\r\n" end
--: is(decode_url, FormatConverter)
local function encode_nothing() return nil end
--: is(encode_nothing, FormatConverter)

-- list_offered_formats(media_types): Returns the formats in which data of these types is offered, the best first. Omits types that have no
--   meaning on Windows.
-- find_available_formats(format_ids): Returns the format to read for each MIME type that these formats can be converted to.
--: ClipboardFormats = { list_offered_formats = Function({ List(String) }, { List(OfferedFormat) }), find_available_formats = Function({ List(Number) }, { Map(String, AvailableFormat) }) }

return function(c, memory)
	--: is(c, win.Library)
	--: is(memory, memories.Memory)
	--: returns(ClipboardFormats)
	local text_reader = buffer_strings(c, memory)
	local function get_format_id(format_name)
		--: is(format_name, String)
		--: returns(Number)
		return c.win_format(format_name) or 0
	end
	local known_formats = nil
	--: is(known_formats, Optional(List(KnownFormat)))
	local function list_known_formats()
		--: returns(List(KnownFormat))
		if known_formats then return known_formats end
		local formats = {
			{ media_type = "text/plain;charset=utf-8", format_id = CF_UNICODETEXT, encode = encode_text, decode = decode_text },
			{ media_type = "text/html", format_id = get_format_id("HTML Format"), encode = encode_html, decode = decode_html },
			{ media_type = "text/rtf", format_id = get_format_id("Rich Text Format"), encode = copy_unchanged, decode = copy_unchanged },
			{ media_type = "image/png", format_id = get_format_id("PNG"), encode = copy_unchanged, decode = copy_unchanged },
			{ media_type = "image/jpeg", format_id = get_format_id("JFIF"), encode = copy_unchanged, decode = copy_unchanged },
			{ media_type = "image/gif", format_id = get_format_id("GIF"), encode = copy_unchanged, decode = copy_unchanged },
			{ media_type = "image/bmp", format_id = CF_DIB, encode = encode_bitmap, decode = decode_bitmap },
			{ media_type = "text/uri-list", format_id = CF_HDROP, encode = encode_file_list, decode = decode_file_list },
			{ media_type = "text/uri-list", format_id = get_format_id("UniformResourceLocatorW"), encode = encode_nothing, decode = decode_url },
		}
		--: is(formats, List(KnownFormat))
		known_formats = formats
		return formats
	end

	local function list_offered_formats(media_types)
		--: is(media_types, List(String))
		--: returns(List(OfferedFormat))
		local offered_formats, has_format_id = {}, {}
		--: is(offered_formats, List(OfferedFormat)); is(has_format_id, Map(Number, Boolean))
		local function add_format(format_id, media_type, encode)
			--: is(format_id, Number); is(media_type, String); is(encode, FormatConverter)
			--: returns()
			if format_id == 0 or has_format_id[format_id] then return end
			has_format_id[format_id] = true
			offered_formats[#offered_formats + 1] = { format_id = format_id, media_type = media_type, encode = encode }
		end
		for _, media_type in ipairs(media_types) do
			local is_known = false
			for _, known_format in ipairs(list_known_formats()) do
				if known_format.media_type == media_type and known_format.encode ~= encode_nothing then
					add_format(known_format.format_id, media_type, known_format.encode)
					is_known = true
				end
			end
			-- Register other types under their own name, as browsers do. Types without "/" belong to X11.
			if not is_known and media_type:find("/", 1, true) and not media_type:find("^x%-special/") and not media_type:find("^text/plain") then add_format(get_format_id(media_type), media_type, copy_unchanged) end
		end
		return offered_formats
	end

	local function find_available_formats(format_ids)
		--: is(format_ids, List(Number))
		--: returns(Map(String, AvailableFormat))
		local formats_by_media_type, has_format_id = {}, {}
		--: is(formats_by_media_type, Map(String, AvailableFormat)); is(has_format_id, Map(Number, Boolean))
		for _, format_id in ipairs(format_ids) do has_format_id[format_id] = true end
		for _, known_format in ipairs(list_known_formats()) do
			if has_format_id[known_format.format_id] and not formats_by_media_type[known_format.media_type] then formats_by_media_type[known_format.media_type] = { format_id = known_format.format_id, decode = known_format.decode } end
		end
		for _, format_id in ipairs(format_ids) do
			local format_name = format_id >= 0xC000 and text_reader.read_buffer_text(function(buffer) return c.win_format_name(format_id, buffer) end)
			if format_name and format_name:find("^%l[%w%-%.]*/[%w%-%.%+;=]+$") and not formats_by_media_type[format_name] then formats_by_media_type[format_name] = { format_id = format_id, decode = copy_unchanged } end
		end
		return formats_by_media_type
	end

	return { list_offered_formats = list_offered_formats, find_available_formats = find_available_formats }
end
