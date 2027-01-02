-- What a locked process does with a PDF file, with PDFium: sandboxed_process.process starts it, and pdf.pdf asks. Nothing here can be relied on by the side that asks, since a broken file may have
-- taken this over.
--
-- Questions, each a word and numbers. `->`: the numbers of the answer. Written: what is in the shared memory then, from its first byte on. All pages and places count from 0. Places on a
-- page are parts of its width and height, from the top left, whatever the file says about its origin and rotation.
--   "font" charset, number, face -> nothing. Before "open": text of this charset (FXFONT_*_CHARSET) whose font isn't in the document is drawn with this face, from 0, of this readable file,
--     from 1. Without one, it isn't drawn
--   "open PASSWORD" size -> 1, count of pages; or 0, why: PASSWORD, NO_PDF, or FAILED. PASSWORD: its bytes in hex, or "". size: of the file in bytes
--   "sizes" first -> count: the width and the height of so many pages from this one on, in points. Written: two doubles each. As many as SLICE_MS is enough for, at least one
--   "tile" page, w, h, x, y, tile_w, tile_h -> tile_w, tile_h. The page is w by h pixels large then, and x, y is where the tile is in it. Written: its pixels, 0xAARRGGBB each
--   "text" page -> count. Written: 5 doubles per letter: its code point, plus GENERATED if it isn't in the file, such as a space that only is a gap, or SOFT if it's a hyphen that ends a
--     line within a word; then left, top, right, bottom
--   "words" first -> count, bytes: the text of so many pages from this one on, for searching, as many as SEARCH_MS is enough for, at least one. Written: the length of each, a double, and
--     then all of them in UTF-8
--   "links" page -> count, bytes. Written: 6 doubles per link: left, top, right, bottom, the number of its target or -1, and the length of its address; then all addresses
--   "outline" -> count, bytes. Written: 3 doubles per entry: its depth from 0, the number of its target or -1, and the length of its title; then all titles in UTF-8. In the order of the file
--   "target" number -> page, 1 if the place is known, x and y in millionths
-- An answer without a count that makes sense, such as for a page that can't be read, is an error.
local child = require("sandboxed_process.child")
local c_harfbuzz = require("c.harfbuzz")
local encodings = require("unicode.encodings")
local hash = require("web.hash")
local harfbuzz = require("text.harfbuzz")
local memories = require("bind.memory")
local pdfium = require("c.pdfium")

--: System = child.ModulePlatform({ pdfium = pdfium.Library, harfbuzz = c_harfbuzz.Library })
-- bytes: the font as PDFium gets it, once it was needed; "" if it can't be read
--: Font = { file = child.ReadableFile, face = Number, bytes = Optional(String) }
--: Open = { document = pdfium.FPDF_DOCUMENT, pages = List({ index = Number, page = pdfium.FPDF_PAGE }) }
-- What takes the user space of a page to the parts of it: x = a * x + c * y + e, y = b * x + d * y + f.
--: Turned = { a = Number, b = Number, c = Number, d = Number, e = Number, f = Number }

local PASSWORD, NO_PDF, FAILED = 1, 2, 3
local GENERATED, SOFT = 2 ^ 21, 2 ^ 22
local SLICE_MS, SEARCH_MS = 20, 40
-- How many pages stay as PDFium has parsed them, so that the next tile of one doesn't take that again.
local KEPT = 3
-- What a file that means harm could make endless.
local MOST_LINKS, MOST_ENTRIES, MOST_DEPTH, MOST_ADDRESS, MOST_TITLE = 10000, 20000, 32, 8192, 4096
local MOST_WORDS = 2 ^ 22
local WIDE = 2 ^ 20

local function work(sys)
	--: is(sys, System)
	--: returns(child.PrepareRequestHandler)
	local c, memory, shared_memory = sys.libraries.pdfium, sys.memory, sys.shared_memory
	local file_size, opened = 0, nil --: is(opened, Optional(Open))
	local fonts = {} --: is(fonts, Map(Number, Font))
	local shaping = harfbuzz(sys.libraries.harfbuzz, memory)
	local targets = {} --: is(targets, List(pdfium.FPDF_DEST))

	local function get(at, room)
		--: is(at, Number); is(room, memories.Bytes)
		--: returns(Number)
		local film, got, wanted = sys.input_file, 0, room:size()
		if not film or at + wanted > file_size then return 0 end
		while got < wanted do
			local more = film.read(at + got, room:subarray(got, wanted - got))
			if not more or more == 0 then return 0 end
			got = got + more
		end
		return 1
	end

	local function load(size, password)
		--: is(size, Number); is(password, Optional(String))
		--: returns(Optional(pdfium.FPDF_DOCUMENT))
		file_size = size
		local access = c.new.FPDF_FILEACCESS(1)
		access:set_m_FileLen(0, size)
		access:set_m_GetBlock(0, get)
		return c.FPDF_LoadCustomDocument(access, password)
	end

	-- PDFium takes the default of a variable font, which is its thinnest weight in some, and thickens what has to be bold by itself.
	local REGULAR = 400
	-- All languages of a collection are in the same file.
	local latest = nil --: is(latest, Optional({ file = child.ReadableFile, bytes = memories.Bytes }))
	local function bytes_of(font)
		--: is(font, Font)
		--: returns(String)
		local known = font.bytes
		if known then return known end
		font.bytes = ""
		local size, got = font.file.size, 0
		if size == 0 then return "" end
		local all = latest and latest.file == font.file and latest.bytes
		if not all then
			local room = memory.Bytes(size)
			while got < size do
				local more = font.file.read(got, room:subarray(got, size - got))
				if not more or more == 0 then return "" end
				got = got + more
			end
			all, latest = room, { file = font.file, bytes = room }
		end
		local own = shaping.create_single_font_file(all:view(0, size), font.face, REGULAR) or ""
		font.bytes = own
		return own
	end

	-- A font's number for PDFium is its charset plus 1, as 0 means that there is none.
	local function use_fonts()
		local info = c.new.FPDF_SYSFONTINFO(1)
		info:set_version(0, 2)
		info:set_MapFont(0, function(_, _, _, charset) return fonts[charset] and charset + 1 or 0 end)
		info:set_GetFontData(0, function(_, number, table_tag, room)
			--: is(number, Number); is(table_tag, Number); is(room, Optional(memories.Bytes))
			local font = fonts[number - 1]
			-- Only the whole file is offered, never a table or a collection.
			if not font or table_tag ~= 0 then return 0 end
			local bytes = bytes_of(font)
			if room and room:size() >= #bytes and bytes ~= "" then room:write_string(0, bytes) end
			return #bytes
		end)
		info:set_DeleteFont(0, function() end)
		c.FPDF_SetSystemFontInfo(info)
	end

	local function write(at, bytes)
		--: is(at, Number); is(bytes, memories.Bytes)
		--: returns()
		if bytes:size() > 0 and not shared_memory.write(at, bytes) then error("the shared memory can't be written", 0) end
	end
	local function write_all(numbers, texts)
		--: is(numbers, List(Number)); is(texts, List(String))
		--: returns(Number)
		local room, text = memory.Doubles(math.max(1, #numbers)), table.concat(texts)
		for i, value in ipairs(numbers) do room:set(i - 1, value) end
		write(0, room:subarray(0, #numbers):bytes())
		if text ~= "" then
			local bytes = memory.Bytes(#text)
			bytes:write_string(0, text)
			write(#numbers * 8, bytes)
		end
		return #text
	end

	local function document()
		--: returns(Open)
		local own = opened
		if not own then error("no document is open", 0) end
		return own
	end

	local function page_at(index)
		--: is(index, Number)
		--: returns(pdfium.FPDF_PAGE)
		local own = document()
		for i, one in ipairs(own.pages) do
			if one.index == index then
				table.remove(own.pages, i)
				own.pages[#own.pages + 1] = one
				return one.page
			end
		end
		local page = c.FPDF_LoadPage(own.document, index)
		if not page then error("the page can't be read", 0) end
		if #own.pages == KEPT then
			local oldest = table.remove(own.pages, 1)
			if oldest then c.FPDF_ClosePage(oldest.page) end
		end
		own.pages[#own.pages + 1] = { index = index, page = page }
		return page
	end

	-- PDFium only tells whole pixels, so it's asked for points that are far apart on a large page.
	local function turned(page)
		--: is(page, pdfium.FPDF_PAGE)
		--: returns(Turned)
		local box = c.new.FS_RECTF(1)
		if not c.FPDF_GetPageBoundingBox(page, box) then error("the page has no size", 0) end
		local left, bottom, wide, high = box:get_left(0), box:get_bottom(0), box:get_right(0) - box:get_left(0), box:get_top(0) - box:get_bottom(0)
		if not (wide > 0 and high > 0) then error("the page has no size", 0) end
		local function at(x, y)
			--: is(x, Number); is(y, Number)
			--: returns(Number, Number)
			local ok, to_x, to_y = c.FPDF_PageToDevice(page, 0, 0, WIDE, WIDE, 0, x, y)
			if not ok or not to_x or not to_y then error("the page has no size", 0) end
			return to_x / WIDE, to_y / WIDE
		end
		local x0, y0 = at(left, bottom)
		local x1, y1 = at(left + wide, bottom)
		local x2, y2 = at(left, bottom + high)
		local a, b, c_, d = (x1 - x0) / wide, (y1 - y0) / wide, (x2 - x0) / high, (y2 - y0) / high
		return { a = a, b = b, c = c_, d = d, e = x0 - a * left - c_ * bottom, f = y0 - b * left - d * bottom }
	end

	local function add_box(numbers, how, box)
		--: is(numbers, List(Number)); is(how, Turned); is(box, pdfium.FS_RECTF)
		--: returns()
		local ax, ay, bx, by = box:get_left(0), box:get_top(0), box:get_right(0), box:get_bottom(0)
		local x1, y1, x2, y2 = how.a * ax + how.c * ay + how.e, how.b * ax + how.d * ay + how.f, how.a * bx + how.c * by + how.e, how.b * bx + how.d * by + how.f
		numbers[#numbers + 1], numbers[#numbers + 2], numbers[#numbers + 3], numbers[#numbers + 4] = math.min(x1, x2), math.min(y1, y2), math.max(x1, x2), math.max(y1, y2)
	end

	local function target(dest)
		--: is(dest, Optional(pdfium.FPDF_DEST))
		--: returns(Number)
		if not dest then return -1 end
		targets[#targets + 1] = dest
		return #targets - 1
	end

	local asked = {} --: is(asked, Map(String, Function({ List(Number), String }, { List(Number) })))
	asked.font = function(numbers)
		local charset, file, face = numbers[1], sys.readable_files[numbers[2] or 0], numbers[3]
		if not charset or not file or not face then error("nobody asks that", 0) end
		fonts[charset] = { file = file, face = face, bytes = nil }
		return {}
	end
	asked.open = function(numbers, password)
		if password:find("[^%x]") or #password % 2 ~= 0 then error("nobody asks that", 0) end
		local given = hash.bytes_from_hex(password)
		local own = load(numbers[1] or 0, given ~= "" and given or nil)
		if not own then
			local why = c.FPDF_GetLastError()
			return { 0, why == c.FPDF_ERR_PASSWORD and PASSWORD or why == c.FPDF_ERR_FORMAT and NO_PDF or FAILED }
		end
		opened = { document = own, pages = {} }
		return { 1, c.FPDF_GetPageCount(own) }
	end
	asked.sizes = function(numbers)
		local own, first, out, size = document(), numbers[1] or 0, {}, c.new.FS_SIZEF(1) --: is(out, List(Number))
		local count, ends = c.FPDF_GetPageCount(own.document), sys.now_ms() + SLICE_MS
		for index = first, count - 1 do
			local ok = c.FPDF_GetPageSizeByIndexF(own.document, index, size)
			out[#out + 1], out[#out + 2] = ok and size:get_width(0) or 0, ok and size:get_height(0) or 0
			if sys.now_ms() >= ends then break end
		end
		write_all(out, {})
		return { #out / 2 }
	end
	asked.tile = function(numbers)
		local page, w, h, x, y, tile_w, tile_h = page_at(numbers[1] or 0), numbers[2] or 0, numbers[3] or 0, numbers[4] or 0, numbers[5] or 0, numbers[6] or 0, numbers[7] or 0
		local wide, high = c.FPDF_GetPageWidthF(page), c.FPDF_GetPageHeightF(page)
		local bitmap = c.FPDFBitmap_Create(tile_w, tile_h, false)
		if not bitmap or not (wide > 0 and high > 0) then error("there's no memory for the page", 0) end
		local matrix, clip = c.new.FS_MATRIX(1), c.new.FS_RECTF(1)
		matrix:set_a(0, w / wide)
		matrix:set_d(0, h / high)
		matrix:set_e(0, -x)
		matrix:set_f(0, -y)
		clip:set_right(0, tile_w)
		clip:set_bottom(0, tile_h)
		c.FPDFBitmap_FillRect(bitmap, 0, 0, tile_w, tile_h, 0xFFFFFFFF)
		c.FPDF_RenderPageBitmapWithMatrix(bitmap, page, matrix, clip, c.FPDF_ANNOT)
		local pixels, stride = c.FPDFBitmap_GetBuffer(bitmap), c.FPDFBitmap_GetStride(bitmap)
		if not pixels or stride ~= tile_w * 4 then error("there's no memory for the page", 0) end
		local room = memory.Bytes(stride * tile_h)
		room:write_string(0, pixels:text(0, stride * tile_h))
		c.FPDFBitmap_Destroy(bitmap)
		write(0, room)
		return { tile_w, tile_h }
	end
	asked.text = function(numbers)
		local page = page_at(numbers[1] or 0)
		local text, how, box, out = c.FPDFText_LoadPage(page), turned(page), c.new.FS_RECTF(1), {} --: is(out, List(Number))
		if not text then error("the page has no text", 0) end
		for i = 0, (c.FPDFText_CountChars(text) or 0) - 1 do
			local is_soft, is_generated = c.FPDFText_IsHyphen(text, i) == 1, c.FPDFText_IsGenerated(text, i) == 1
			out[#out + 1] = c.FPDFText_GetUnicode(text, i) % GENERATED + (is_soft and SOFT or is_generated and GENERATED or 0)
			if c.FPDFText_GetLooseCharBox(text, i, box) then
				add_box(out, how, box)
			else
				for _ = 1, 4 do out[#out + 1] = 0 end
			end
		end
		c.FPDFText_ClosePage(text)
		write_all(out, {})
		return { #out / 5 }
	end
	asked.words = function(numbers)
		local own, first, sizes, texts, box = document(), numbers[1] or 0, {}, {}, c.new.FS_RECTF(1) --: is(sizes, List(Number)); is(texts, List(String))
		local ends, bytes = sys.now_ms() + SEARCH_MS, 0
		for index = first, c.FPDF_GetPageCount(own.document) - 1 do
			-- Not one of those that stay, as it's likely that this one is needed only once.
			local page, one = c.FPDF_LoadPage(own.document, index), ""
			local text = page and c.FPDFText_LoadPage(page)
			local count = text and c.FPDFText_CountChars(text) or 0
			if page and text and count > 0 and c.FPDF_GetPageBoundingBox(page, box) then
				-- More than there are letters, as line ends are added, and some letters take two.
				local room = memory.UInt16s(count * 2 + 64)
				local got = c.FPDFText_GetBoundedText(text, box:get_left(0), box:get_top(0), box:get_right(0), box:get_bottom(0), room)
				one = encodings.decode_reversibly(room:subarray(0, math.max(0, math.min(got, room:size()))):bytes():text(0, math.max(0, math.min(got, room:size())) * 2), "utf-16le"):gsub("%z+$", "")
			end
			if text then c.FPDFText_ClosePage(text) end
			if page then c.FPDF_ClosePage(page) end
			sizes[#sizes + 1], texts[#texts + 1], bytes = #one, one, bytes + #one
			if sys.now_ms() >= ends or bytes > MOST_WORDS then break end
		end
		return { #sizes, write_all(sizes, texts) }
	end
	asked.links = function(numbers)
		local own, page = document(), page_at(numbers[1] or 0)
		local how, box, at, out, addresses = turned(page), c.new.FS_RECTF(1), 0, {}, {} --: is(out, List(Number)); is(addresses, List(String)); is(at, Number)
		local room = memory.Bytes(MOST_ADDRESS)
		while #addresses < MOST_LINKS do
			local ok, next_at, link = c.FPDFLink_Enumerate(page, at)
			if not ok or not next_at or not link or next_at <= at then break end
			at = next_at
			if c.FPDFLink_GetAnnotRect(link, box) then
				local address, action = "", c.FPDFLink_GetAction(link)
				if action and c.FPDFAction_GetType(action) == c.PDFACTION_URI then
					local size = c.FPDFAction_GetURIPath(own.document, action, room)
					if size > 1 and size <= MOST_ADDRESS then address = room:text(0, size - 1) end
				end
				local to = address == "" and target(c.FPDFLink_GetDest(own.document, link)) or -1
				if address ~= "" or to >= 0 then
					add_box(out, how, box)
					out[#out + 1], out[#out + 2], addresses[#addresses + 1] = to, #address, address
				end
			end
		end
		return { #addresses, write_all(out, addresses) }
	end
	asked.outline = function()
		local own, out, titles, room = document(), {}, {}, memory.Bytes(MOST_TITLE) --: is(out, List(Number)); is(titles, List(String))
		local function add(first, depth)
			--: is(first, Optional(pdfium.FPDF_BOOKMARK)); is(depth, Number)
			--: returns()
			local entry = first
			while entry and #titles < MOST_ENTRIES do
				local size = c.FPDFBookmark_GetTitle(entry, room)
				-- UTF-16LE with a zero at its end.
				local title = size > 2 and size <= MOST_TITLE and encodings.decode_reversibly(room:text(0, size - 2), "utf-16le") or ""
				out[#out + 1], out[#out + 2], out[#out + 3], titles[#titles + 1] = depth, target(c.FPDFBookmark_GetDest(own.document, entry)), #title, title
				if depth < MOST_DEPTH then add(c.FPDFBookmark_GetFirstChild(own.document, entry), depth + 1) end
				entry = c.FPDFBookmark_GetNextSibling(own.document, entry)
			end
		end
		add(c.FPDFBookmark_GetFirstChild(own.document, nil), 0)
		return { #titles, write_all(out, titles) }
	end
	asked.target = function(numbers)
		local own, dest = document(), targets[(numbers[1] or 0) + 1]
		local index = dest and c.FPDFDest_GetDestPageIndex(own.document, dest)
		if not dest or not index then error("it leads nowhere", 0) end
		local ok, has_x, has_y, _, x, y = c.FPDFDest_GetLocationInPage(dest)
		if not ok or has_y ~= 1 or not y then return { index, 0, 0, 0 } end
		local how, from_left = turned(page_at(index)), has_x == 1 and x or 0
		local function millionths(value)
			--: is(value, Number)
			--: returns(Number)
			return math.floor(math.max(0, math.min(1, value)) * 1e6 + 0.5)
		end
		return { index, 1, millionths(how.a * from_left + how.c * y + how.e), millionths(how.b * from_left + how.d * y + how.f) }
	end

	local function prepare()
		-- LuaJIT makes the memory that C calls it through with the first such function, and lua/bind a type for each kind of them, which a locked process can't.
		load(0, nil)
		use_fonts()
		return function(numbers, text)
			--: is(numbers, List(Number)); is(text, String)
			local word, rest = text:match("^(%l+) ?(.*)$")
			local answer = asked[word or ""]
			if not answer then error("nobody asks that", 0) end
			return answer(numbers, rest or ""), ""
		end
	end
	--: is(prepare, child.PrepareRequestHandler)
	return prepare
end
return work
