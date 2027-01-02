-- Reads and writes text files. Web pages use page/pdog/text_files.js instead, because strings there don't consist of bytes.
--
--   text_files.recognized(bytes, language, most) -> the id of the encoding (unicode.encodings), and whether it's a guess; or nil if it isn't a text. bytes: the first `most` bytes, or the whole file if nil. language: as in encodings.guess_encoding
--   text_files.encodings: all encodings. text_files.label(id) -> its name
--   text_files.decoded(bytes, id) -> the content in UTF-8, with its byte order mark and line endings, and a Written, which is needed for encoding it again
--   text_files.encoded(content, written) -> bytes; or nil, the character that can't be encoded, and its line. Only nil if the result couldn't be decoded to the same content
--   text_files.unwritten(id) -> a Written for another encoding. text_files.sample(bytes) -> a short part, for comparing how encodings decode it
--   The following functions take content in UTF-8:
--   text_files.is_text(bytes): whether it's UTF-8 without control characters that don't occur in texts. text_files.whole_letters(begins, most): the first `most` bytes of a file, or all if it has fewer, without
--     an incomplete character at the end
--   text_files.read(bytes) -> its text with "\n" as line endings, and its Form. text_files.read_as(bytes, form) -> its text for a known Form. text_files.write(text, form) -> bytes
--   Long texts are read and written in parts, as putting them together would take several times their memory:
--   text_files.reader({ id, is_guess, language }) -> Reader. id: the encoding, or nil to recognize it. is_guess: nobody has said it, so one that is certain counts instead
--     add(bytes, is_last) -> "more"; or "again": it's in another encoding than its beginning looked like, so it has to be read from the beginning again, by a reader with next_id() as its id; or
--       "none": it isn't a text
--     finish() -> Read: content (a Version of ui.text_field), form, written, id, is_guess, sample. After the last part
--   text_files.PART: how long the parts are: a file of no more is read and written at once. text_files.is_long(content): whether it's to be written in parts
--   text_files.writer(content, form, written) -> next() -> the next bytes; nil after the last; or nil and why: as encoded, with the letter "" if there is none to tell of
--     Form: mark: the byte order mark, or "". ends: "\r\n" if all lines end with it, otherwise "\n"
--   text_files.digest(text) -> a hash, to recognize the same text. text_files.digest_of(content): the same of text.piece_tree, known from then on. text_files.is_of(said, content): whether that is what was said about it: its digest, or its text or another digest, as earlier versions did. text_files.is_digest_of(said, text): whether it was made from this text, also by an earlier version
local bit = require("bit")
local encodings = require("unicode.encodings")
local hash = require("web.hash")
local json = require("web.json")
local pieces = require("text.piece_tree")

local M = {}

local band, bor, bxor, rol, tobit, tohex = bit.band, bit.bor, bit.bxor, bit.rol, bit.tobit, bit.tohex
local byte, min = string.byte, math.min

--: Form = { mark = String, ends = String }

--: local Written = encodings.EncodingInfo
--: ToRead = { id = Optional(String), is_guess = Boolean, language = Optional(String) }
--: Read = { content = pieces.PieceTree, form = Form, written = Written, id = String, is_guess = Boolean, sample = String }
--: Added = OneOf("more", "again", "none")
--: Reader = { add = Function({ String, Boolean }, { Added }), finish = Function({}, { Read }), next_id = Function({}, { String }) }
--: Wrong = { letter = String, line = Number }

M.encodings = encodings.encoding_list
M.label = encodings.get_encoding_label
M.unwritten = encodings.create_encoding_info

local MARK = "\239\187\191"

-- In a single pass, 8 bytes at a time where they are ASCII: 100 MB take 0.1 s.
local function is_text(bytes)
	--: is(bytes, String)
	--: returns(Boolean)
	local i, n = 1, #bytes
	while i <= n do
		local a, b, c, d, e, f, g, h = byte(bytes, i, i + 7)
		a = a or 0
		if b and c and d and e and f and g and h and band(bor(a, b, c, d, e, f, g, h), 0x80) == 0 and a >= 32 and b >= 32 and c >= 32 and d >= 32 and e >= 32 and f >= 32 and g >= 32 and h >= 32 then i = i + 8
		elseif a < 0x80 then
			if a < 32 and (a < 9 or a > 13) and a ~= 27 then return false end
			i = i + 1
		else
			-- As in json.is_utf8.
			local more, low, high = 0, 0x80, 0xBF
			if a >= 0xC2 and a <= 0xDF then more = 1
			elseif a >= 0xE0 and a <= 0xEF then more, low, high = 2, a == 0xE0 and 0xA0 or 0x80, a == 0xED and 0x9F or 0xBF
			elseif a >= 0xF0 and a <= 0xF4 then more, low, high = 3, a == 0xF0 and 0x90 or 0x80, a == 0xF4 and 0x8F or 0xBF
			else return false end
			if not b or b < low or b > high then return false end
			if more > 1 and (not c or c < 0x80 or c > 0xBF) or more > 2 and (not d or d < 0x80 or d > 0xBF) then return false end
			i = i + more + 1
		end
	end
	return true
end
M.is_text = is_text
function M.whole_letters(begins, most)
	--: is(begins, String); is(most, Number)
	--: returns(String)
	return #begins < most and begins or (begins:gsub("[\192-\255][\128-\191]*$", ""))
end

function M.recognized(bytes, language, most)
	--: is(bytes, String); is(language, Optional(String)); is(most, Optional(Number))
	--: returns(Optional(String), Boolean)
	-- The header of a Ren'Py archive (game_engine_files.renpy_archives), of versions 2 and 3. It is a line of text, and what follows can be text
	-- too, but the file opens as a folder.
	if bytes:find("^RPA%-[23]%.0 %x+") then return nil, false end
	local is_whole = not most or #bytes < most
	local marked = encodings.detect_byte_order_mark(bytes)
	local begins = is_whole and bytes or marked and marked ~= "utf-8" and bytes:sub(1, #bytes - #bytes % 2) or bytes:gsub("[\192-\255][\128-\191]*$", "")
	if is_text(begins) then return "utf-8", false end
	if marked then return is_text((encodings.decode_reversibly(begins, marked))) and marked or nil, false end
	local has_zeros = begins:find("%z") ~= nil
	if not has_zeros and begins:find("[\1-\8\14-\26\28-\31]") then return nil, false end
	-- Below 0x30 there is always a character of its own, so none is cut off there.
	local id = encodings.guess_encoding(is_whole and bytes or has_zeros and begins or bytes:match("^(.*[%z\1-\47])[\48-\255]*$") or bytes, language)
	if has_zeros and id ~= "utf-16le" and id ~= "utf-16be" then return nil, false end
	return id, id ~= "utf-8"
end

function M.decoded(bytes, id)
	--: is(bytes, String); is(id, String)
	--: returns(String, Written)
	if id == "utf-8" and (is_text(bytes) or json.is_utf8(bytes)) then return bytes, encodings.create_encoding_info(id) end
	return encodings.decode_reversibly(bytes, id)
end

function M.encoded(content, written)
	--: is(content, String); is(written, Written)
	--: returns(Optional(String), Optional(String), Optional(Number))
	if written.encoding_id == "utf-8" and written.invalid_code_unit_count == 0 then return content, nil, nil end
	local bytes, letter = encodings.encode_text(content, written)
	if not bytes then
		local _, before = content:sub(1, (content:find(letter or "", 1, true) or 1) - 1):gsub("\n", "")
		return nil, letter, before + 1
	end
	-- What was typed next to bytes that mean nothing can mean something together with them.
	return (encodings.is_certainly_reversible(content, written.encoding_id) or encodings.decode_reversibly(bytes, written.encoding_id) == content) and bytes or nil, nil, nil
end

-- From a place where no character is cut off.
local BEFORE, SAMPLE = 24, 72
function M.sample(bytes)
	--: is(bytes, String)
	--: returns(String)
	if bytes:sub(1, 512):find("%z") then return bytes:sub(1, 2 * SAMPLE) end
	local at = bytes:find("[\128-\255]") or 1
	local from = at
	while from > 1 and at - from < BEFORE and not bytes:find("^[\r\n]", from - 1) do from = from - 1 end
	local some = bytes:sub(from, from + SAMPLE):match("^[^\r\n]*") or ""
	return #some > SAMPLE and some:match("^(.*[%z\1-\47])[\48-\255]*$") or some
end

function M.read(bytes)
	--: is(bytes, String)
	--: returns(String, Form)
	local mark = bytes:sub(1, 3) == MARK and MARK or ""
	local text = bytes:sub(#mark + 1)
	if not text:find("\r", 1, true) then return text, { mark = mark, ends = "\n" } end
	local _, crlf = text:gsub("\r\n", "")
	local _, lf = text:gsub("\n", "")
	local form = { mark = mark, ends = crlf > 0 and crlf == lf and "\r\n" or "\n" } --: is(form, Form)
	if form.ends == "\r\n" then text = text:gsub("\r\n", "\n") end
	return text, form
end

function M.read_as(bytes, form)
	--: is(bytes, String); is(form, Form)
	--: returns(String)
	local text = bytes:sub(1, 3) == MARK and bytes:sub(#MARK + 1) or bytes
	if form.ends == "\r\n" then text = text:gsub("\r\n", "\n") end
	return text
end

function M.write(text, form)
	--: is(text, String); is(form, Form)
	--: returns(String)
	-- Joining would copy a long text twice.
	if form.mark == "" and form.ends == "\n" then return text end
	return form.mark .. (form.ends == "\n" and text or text:gsub("\n", "\r\n"))
end

-- In parts ----------------------------------------------------------------------------------------------------------

local PART = 8 * 2 ^ 20
M.PART = PART
function M.is_long(content)
	--: is(content, pieces.PieceTree)
	--: returns(Boolean)
	return content.byte_count > PART
end

-- How many bytes at the end belong to a character that may go on.
local function cut_letter(bytes)
	--: is(bytes, String)
	--: returns(Number)
	for k = 1, min(3, #bytes) do
		local one = byte(bytes, -k) or 0
		if one >= 0xC0 then return k end
		if one < 0x80 then return 0 end
	end
	return 0
end
local function count(text, what)
	--: is(text, String); is(what, String)
	--: returns(Number)
	local found, at = 0, text:find(what, 1, true)
	while at do found, at = found + 1, text:find(what, at + #what, true) end
	return found
end

function M.reader(o)
	--: is(o, ToRead)
	--: returns(Reader)
	local id, is_guess, decoder, next_id = o.id, o.is_guess, nil, "" --: is(decoder, Optional(encodings.EncodedTextDecoder))
	local rest, held, mark, ends, content, sample = "", "", nil, nil, pieces.from_text(""), nil
	--: is(mark, Optional(String)); is(ends, Optional(String)); is(sample, Optional(String))
	-- text: decoded, and whole characters.
	local function take(text, is_last)
		--: is(text, String); is(is_last, Boolean)
		--: returns(Boolean)
		if held ~= "" then text, held = held .. text, "" end
		if not is_last and byte(text, -1) == 13 then text, held = text:sub(1, -2), "\r" end
		if not mark and text ~= "" then
			mark = text:sub(1, 3) == MARK and MARK or ""
			if mark ~= "" then text = text:sub(#MARK + 1) end
		end
		if not is_text(text) then return false end
		if ends ~= "\n" and text:find("\n", 1, true) then
			local before = ends
			ends = count(text, "\r\n") == count(text, "\n") and "\r\n" or "\n"
			if before and ends == "\n" then
				-- Not all lines end the same way, so all ends stay as they are.
				local all, at = pieces.from_text(""), 0
				while at < content.byte_count do
					all, at = pieces.concatenate(all, pieces.from_text((pieces.get_text_range(content, at, at + PART):gsub("\n", "\r\n")))), at + PART
				end
				content = all
			end
		end
		if ends == "\r\n" then text = text:gsub("\r\n", "\n") end
		content = pieces.concatenate(content, pieces.from_text(text))
		return true
	end
	-- What makes nothing of the bytes so far known: the encoding that they look like.
	local function begin(bytes, is_last)
		--: is(bytes, String); is(is_last, Boolean)
		--: returns(Boolean)
		local now, is_only_guess = M.recognized(bytes, o.language, not is_last and #bytes or nil)
		if not now then return false end
		id, is_guess = now, is_only_guess
		if now ~= "utf-8" or is_only_guess then decoder = encodings.create_decoder(now) end
		return true
	end
	local is_first = true
	local function add(bytes, is_last)
		--: is(bytes, String); is(is_last, Boolean)
		--: returns(Added)
		if rest ~= "" then bytes, rest = rest .. bytes, "" end
		if is_first then
			is_first = false
			if (not id or is_guess) and not begin(bytes, is_last) then return "none" end
			-- Nothing better is known by now than what the person has seen so far.
			if is_guess and o.id then id = o.id end
			if id and (is_guess or id ~= "utf-8") then decoder = encodings.create_decoder(id) end
		end
		if not sample or not sample:find("[\128-\255]") then sample = M.sample(bytes) end
		local own = decoder
		if own then return take(own.decode_chunk(bytes, is_last), is_last) and "more" or "none" end
		local tail = is_last and 0 or cut_letter(bytes)
		if tail > 0 then bytes, rest = bytes:sub(1, -tail - 1), bytes:sub(-tail) end
		if is_text(bytes) then return take(bytes, is_last) and "more" or "none" end
		if o.id then
			-- Somebody has said that it's UTF-8, so what isn't stays as it is.
			own = encodings.create_decoder("utf-8")
			decoder = own
			return take(own.decode_chunk(bytes, is_last), is_last) and "more" or "none"
		end
		local now = M.recognized(bytes, o.language, not is_last and #bytes or nil)
		if not now then return "none" end
		next_id = now
		return "again"
	end
	return { add = add, next_id = function() return next_id end, finish = function()
		local own = decoder
		return { content = content, form = { mark = mark or "", ends = ends or "\n" }, written = own and own.encoding_info or encodings.create_encoding_info("utf-8"), id = id or "utf-8", is_guess = is_guess, sample = sample or "" }
	end }
end

-- What is typed next to bytes that mean nothing can mean something together with them, but never across the end of a line. So parts end there, if one is near.
local NEAR = 65536
function M.writer(content, form, written)
	--: is(content, pieces.PieceTree); is(form, Form); is(written, Written)
	--: returns(Function({}, { Optional(String), Optional(Wrong) }))
	local at, lines, is_first = 0, 0, true
	return function()
		if at >= content.byte_count and not is_first then return nil, nil end
		local to = min(content.byte_count, at + PART)
		if to < content.byte_count then
			local near = pieces.get_text_range(content, to - NEAR, to)
			local k = #near
			while k > 0 and byte(near, k) ~= 10 do k = k - 1 end
			if k > 0 then to = to - #near + k else to = to - cut_letter(near) end
		end
		local text = pieces.get_text_range(content, at, to)
		local before = lines
		if written.encoding_id ~= "utf-8" then lines = lines + count(text, "\n") end
		at = to
		local bytes, letter, line = M.encoded(M.write(text, { mark = is_first and form.mark or "", ends = form.ends }), written)
		is_first = false
		if bytes then return bytes, nil end
		local wrong = { letter = letter or "", line = before + (line or 1) } --: is(wrong, Wrong)
		return nil, wrong
	end
end

-- How long a digest is.
local DIGEST = 32
-- How much is hashed at once: a multiple of 16, and long enough that LuaJIT gives its memory back (as in text.piece_tree).
local WINDOW = 262144
-- 128 bits, of which any change of a single word changes at least one. It's no cryptographic hash: 100 MB take 0.06 s, which would be 2.3 s with SHA-256 in Lua.
local function hashed(content)
	--: is(content, pieces.PieceTree)
	--: returns(String)
	local count = content.byte_count
	local x, y, z, w = tobit(count), 0x1E3779B1, 0x7F4A7C15, 0x2545F491
	local rest = count % 16
	local function add(s, last)
		--: is(s, String); is(last, Number)
		--: returns()
		for i = 1, last, 16 do
			local a, b, c, d, e, f, g, h = byte(s, i, i + 7)
			local i_, j, k, l, m, n, o, p = byte(s, i + 8, i + 15)
			x = tobit(rol(bxor(x, (a or 0) + (b or 0) * 0x100 + (c or 0) * 0x10000 + (d or 0) * 0x1000000), 13) * 5 + w)
			y = tobit(rol(bxor(y, (e or 0) + (f or 0) * 0x100 + (g or 0) * 0x10000 + (h or 0) * 0x1000000), 15) * 5 + x)
			z = tobit(rol(bxor(z, (i_ or 0) + (j or 0) * 0x100 + (k or 0) * 0x10000 + (l or 0) * 0x1000000), 17) * 5 + y)
			w = tobit(rol(bxor(w, (m or 0) + (n or 0) * 0x100 + (o or 0) * 0x10000 + (p or 0) * 0x1000000), 19) * 5 + z)
		end
	end
	for at = 0, count - rest - 1, WINDOW do add(pieces.get_text_range(content, at, at + WINDOW), min(WINDOW, count - rest - at)) end
	if rest > 0 then add(pieces.get_text_range(content, count - rest, count) .. ("\0"):rep(16 - rest), 16) end
	return tohex(x) .. tohex(y) .. tohex(z) .. tohex(w)
end

local digests = weak_map() --: is(digests, Map(pieces.PieceTree, String))
-- Cached, because it's often called for the same content.
function M.digest_of(content)
	--: is(content, pieces.PieceTree)
	--: returns(String)
	local known = digests[content]
	if known then return known end
	local new = hashed(content)
	digests[content] = new
	return new
end

function M.digest(text)
	--: is(text, String)
	--: returns(String)
	return hashed(pieces.from_text(text))
end

function M.is_digest_of(said, text)
	--: is(said, String); is(text, String)
	--: returns(Boolean)
	-- Earlier versions had SHA-256.
	return said == (#said == 64 and hash.hex_from_bytes(hash.sha256(text)) or M.digest(text))
end

function M.is_of(said, content)
	--: is(said, String); is(content, pieces.PieceTree)
	--: returns(Boolean)
	if #said == DIGEST then return said == M.digest_of(content) end
	local text = pieces.get_text(content)
	return said == text or M.is_digest_of(said, text)
end

return M
