-- What the client and the server of the Language Server Protocol (3.17) share: the framing of messages, URIs and positions.
local percent_encoding = require("web.percent_encoding")
local M = {}

-- MAX_MESSAGE_BYTES: The maximum size of a message. MAX_HEADER_BYTES: The maximum size of its header.
local MAX_MESSAGE_BYTES, MAX_HEADER_BYTES = 32 * 2 ^ 20, 4096

-- Returns a function that takes the received bytes. It calls on_message(message) for each complete message ("Base Protocol"). If the
-- data is invalid or a message is too long, it calls on_invalid_data() once and ignores everything after that.
function M.create_message_decoder(on_message, on_invalid_data)
	--: is(on_message, Function({ String }, {})); is(on_invalid_data, Function({}, {}))
	--: returns(Function({ String }, {}))
	-- needed_byte_count: The next message is incomplete until there are this many bytes.
	local parts, byte_count, needed_byte_count, is_over = {}, 0, 0, false
	--: is(parts, List(String))
	local function give_up()
		parts, is_over = {}, true
		on_invalid_data()
	end
	return function(data)
		--: is(data, String)
		if is_over then return end
		parts[#parts + 1], byte_count = data, byte_count + #data
		while byte_count >= needed_byte_count do
			local received = table.concat(parts)
			parts, needed_byte_count = { received }, 0
			local header, content_position = received:sub(1, MAX_HEADER_BYTES):match("^(.-)\r\n\r\n()")
			if not header or not content_position then
				if byte_count >= MAX_HEADER_BYTES then give_up() end
				return
			end
			local content_length = tonumber(("\r\n" .. header:lower()):match("\r\ncontent%-length:%s*(%d+)") or "")
			if not content_length or content_length > MAX_MESSAGE_BYTES then return give_up() end
			local message_end = content_position + content_length - 1
			if byte_count < message_end then
				needed_byte_count = message_end
				return
			end
			parts, byte_count = { received:sub(message_end + 1) }, byte_count - message_end
			on_message(received:sub(content_position, message_end))
		end
	end
end

function M.encode_message(message)
	--: is(message, String)
	--: returns(String)
	return "Content-Length: " .. #message .. "\r\n\r\n" .. message
end

function M.percent_encode_path(path)
	--: is(path, String)
	--: returns(String)
	return (path:gsub("[^%w/._~-]", function(character) return ("%%%02X"):format(character:byte() or 0) end))
end

-- Returns the same text for all spellings of a URI, so that URIs can be compared.
function M.percent_decode_uri(uri)
	--: is(uri, String)
	--: returns(String)
	return (percent_encoding.decode(uri))
end

-- Returns the position (from 1) of the first byte of each line. A line ends with "\n", "\r\n" or "\r" ("Text Documents").
function M.list_line_starts(text)
	--: is(text, String)
	--: returns(List(Number))
	local line_starts, position = { 1 }, 1
	while true do
		local line_end = text:find("[\r\n]", position)
		if not line_end then return line_starts end
		position = text:sub(line_end, line_end + 1) == "\r\n" and line_end + 2 or line_end + 1
		line_starts[#line_starts + 1] = position
	end
end

-- Returns the position of the last byte of a line, without its line break.
local function get_line_end(text, line_starts, line_number)
	--: is(text, String); is(line_starts, List(Number)); is(line_number, Number)
	--: returns(Number)
	local next_line_start = line_starts[line_number + 1]
	if not next_line_start then return #text end
	return next_line_start - (text:sub(next_line_start - 2, next_line_start - 1) == "\r\n" and 3 or 2)
end

-- Returns the line and the character, both from 0. byte_offset: An offset from 0. is_utf8: Characters are bytes; otherwise UTF-16 code
-- units.
function M.position_from_byte_offset(text, line_starts, byte_offset, is_utf8)
	--: is(text, String); is(line_starts, List(Number)); is(byte_offset, Number); is(is_utf8, Boolean)
	--: returns(Number, Number)
	local low, high = 1, #line_starts
	while low < high do
		local middle = math.ceil((low + high) / 2)
		if (line_starts[middle] or 1) <= byte_offset + 1 then low = middle else high = middle - 1 end
	end
	local text_before = text:sub(line_starts[low] or 1, math.min(byte_offset, get_line_end(text, line_starts, low)))
	if is_utf8 then return low - 1, #text_before end
	local character = 0
	for character_bytes in text_before:gmatch("[%z\1-\127\194-\244][\128-\191]*") do if type(character_bytes) == "string" then character = character + (#character_bytes == 4 and 2 or 1) end end
	return low - 1, character
end

-- Returns the nearest offset for a position outside of the line or the text.
function M.byte_offset_from_position(text, line_starts, line, character, is_utf8)
	--: is(text, String); is(line_starts, List(Number)); is(line, Number); is(character, Number); is(is_utf8, Boolean)
	--: returns(Number)
	local line_start = line_starts[line + 1]
	if not line_start then return line < 0 and 0 or #text end
	local line_end, remaining_units = get_line_end(text, line_starts, line + 1), math.max(0, character)
	if is_utf8 then return math.min(line_start - 1 + remaining_units, line_end) end
	local position = line_start
	while remaining_units > 0 and position <= line_end do
		local first_byte = text:byte(position) or 0
		local character_byte_count = first_byte < 0x80 and 1 or first_byte < 0xE0 and 2 or first_byte < 0xF0 and 3 or 4
		position, remaining_units = position + character_byte_count, remaining_units - (character_byte_count == 4 and 2 or 1)
	end
	return math.min(position - 1, line_end)
end

return M
