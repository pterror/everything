-- Reads PDF files, each in a locked process (sandboxed_process.process, pdf.sandboxed_pdf_reader), which gets that one file and nothing else. All that it answers is checked here, as a broken file may have taken it over.
-- Whatever shows PDF files only knows this interface, so that another reader can take PDFium's place, or a program that is installed.
--
--   pdf.reader({ start, files, memory, root, wake, now_ms, library }) -> a Reader. start: a sandboxed_process.process'. library(): what lua/linux.lua takes for PDFium, or nil if it isn't there
--   Reader:
--     open(path, password, fonts, told): told(document), or told(nil, why, needs_password): once, while the program waits for something. password: nil at first. fonts: for text whose font isn't
--       in the file. script: ISO 15924, one of M.SCRIPTS; file: its path; face: which of its faces, from 0
--   Document:
--     count: how many pages it has. They count from 1, everywhere here
--     size(page) -> its width and height in points. Those of pages that weren't looked at yet are taken from the last that is known. changed(hear): hear() when more of them are known, or when
--       targets have to be asked for again; one at a time
--     tile(page, w, h, x, y, tile_w, tile_h, told): what the page looks like if it's w by h pixels large, for the tile at x, y of it. told(image), or told(nil, why)
--     text(page, told): told(letters), or told(nil, why)
--     no_letters: those of a page without any
--     words(first, told): told(texts), those of some pages from this one on, for searching, or told(nil, why). They have about the letters that text() gives
--     links(page, told): told(links), or told(nil, why). outline(told): told(entries), or told(nil, why)
--     target(target, told): told(page, y): y: how far down on it, from 0 to 1, or told(nil)
--     close(): nothing is told any more
--   Letters: codes: code points. boxes: four numbers per letter: left, top, right, bottom, as parts of the size of the page. is_soft: the letter is the hyphen at the end of a line within a word
--   Link: box: as above. address, or target. Entry: title, depth from 0, target: nil if it leads nowhere
-- What is asked is answered in this order, one after the other, so whoever wants many tiles asks for the next when it has one.
local files = require("files.file_system")
local json = require("web.json")
local memories = require("bind.memory")
local message = require("sandboxed_process.message")
local pixel_images = require("draw.pixel_image")
local processes = require("sandboxed_process.process")
local hash = require("web.hash")

local M = {}

-- For how long the process may calculate until it's ready, for a file as a whole, and for one page or a tile of it (ms, all threads together).
local START_MS, OPEN_MS, PAGE_MS = 20000, 20000, 30000
-- The addresses that it may have, and what it may hand over at once (bytes). A scan of 600 dpi takes 140 MB while it's drawn.
local MOST_MEMORY, MOST_FILE = 2 ^ 30, 2 ^ 26
local MOST_PAGES, MOST_LETTERS, MOST_LINKS, MOST_ENTRIES, MOST_TEXT = 200000, 1000000, 10000, 20000, 2 ^ 24
-- The largest page that a PDF file can have is 200 inches, which its UserUnit can multiply. Points.
local MOST_SIZE = 1e6
-- As in pdf.sandboxed_pdf_reader.
local PASSWORD, NO_PDF = 1, 2
local GENERATED, SOFT = 2 ^ 21, 2 ^ 22
local USUAL_W, USUAL_H = 612, 792

-- The scripts that have a charset of their own in PDFium, but no font (FXFONT_*_CHARSET in fpdf_sysfontinfo.h).
M.SCRIPTS = { Jpan = 128, Kore = 129, Hans = 134, Hant = 136 } --: is(M.SCRIPTS, Map(String, Number))

--: Font = { script = String, file = String, face = Number }
--: Target = { number = Number, turn = Number }
--: Letters = { codes = List(Number), is_soft = List(Boolean), boxes = memories.Doubles }
--: Link = { left = Number, top = Number, right = Number, bottom = Number, address = Optional(String), target = Optional(Target) }
--: Entry = { title = String, depth = Number, target = Optional(Target) }
--: Document = { count = Number, no_letters = Letters, size = Function({ Number }, { Number, Number }), set_change_callback = Function({ Function({}, {}) }, {}),
--:     tile = Function({ Number, Number, Number, Number, Number, Number, Number, Function({ Optional(pixel_images.PixelImage), Optional(String) }, {}) }, {}),
--:     text = Function({ Number, Function({ Optional(Letters), Optional(String) }, {}) }, {}), words = Function({ Number, Function({ Optional(List(String)), Optional(String) }, {}) }, {}), links = Function({ Number, Function({ Optional(List(Link)), Optional(String) }, {}) }, {}),
--:     outline = Function({ Function({ Optional(List(Entry)), Optional(String) }, {}) }, {}), target = Function({ Target, Function({ Optional(Number), Optional(Number) }, {}) }, {}), close = Function({}, {}) }
--: Opened = Function({ Optional(Document), Optional(String), Optional(Boolean) }, {})
--: Reader = { open = Function({ String, Optional(String), List(Font), Opened }, {}) }
--: Options = { start = Function({ processes.SandboxedProcessOptions }, { Optional(processes.SandboxedProcess), Optional(String) }), files = files.FileSystem, memory = memories.Memory, root = String,
--:     wake = Function({ Function({}, {}), Optional(Number) }, {}), now_ms = Function({}, { Number }), library = Function({}, { Optional(String) }) }
--: is_data_type(Options)
-- turn: which of the processes, one after the other, it was asked for. answered: with the numbers, or nil and why
--: Question = { numbers = List(Number), text = String, most_ms = Number, page = Optional(Number), turn = Optional(Number), answered = Function({ Optional(List(Number)), Optional(String) }, {}) }
--: Started = { process = processes.SandboxedProcess, file = files.OpenFile }

local WRONG = "the reader process sent invalid data"

function M.reader(o)
	--: is(o, Options)
	--: returns(Reader)
	local memory = o.memory

	-- first: whether it's opened for the first time. told: once it is open, with the count of its pages
	local function begin(path, password, fonts, told)
		--: is(path, String); is(password, Optional(String)); is(fonts, List(Font)); is(told, Function({ Optional(Started), Number, Optional(String), Boolean }, {}))
		--: returns()
		local library = o.library()
		if not library then return told(nil, 0, "PDFium isn't available", false) end
		local file, why = o.files.open_file_for_reading(path)
		if not file then return told(nil, 0, why or "it can't be read", false) end
		local own = file
		local size, trouble = own:size()
		if not size then
			own:close()
			return told(nil, 0, trouble or "it can't be read", false)
		end
		local paths, asks = {}, {} --: is(paths, List(String)); is(asks, List(List(Number)))
		for _, font in ipairs(fonts) do
			local charset, number = M.SCRIPTS[font.script], nil --: is(number, Optional(Number))
			for i, known in ipairs(paths) do number = known == font.file and i or number end
			if not number then
				number = #paths + 1
				paths[number] = font.file
			end
			if charset then asks[#asks + 1] = { charset, number, font.face } end
		end
		local work = { module_folder_path = o.root .. "/lua/", module_name = "pdf/sandboxed_pdf_reader", libraries = { library, "harfbuzz" }, input_file = own, readable_file_paths = paths, limits = { max_memory_bytes = MOST_MEMORY, max_shared_memory_bytes = MOST_FILE }, max_start_cpu_ms = START_MS }
		--: is(work, processes.SandboxedProcessOptions)
		local process, cause = o.start(work)
		if not process then
			own:close()
			return told(nil, 0, cause or "the reader process can't be started", false)
		end
		local running = process
		-- If this fails, the process has ended, which the next question tells.
		for _, numbers in ipairs(asks) do running:send_request(numbers, "font", OPEN_MS, function() end) end
		local hex = hash.hex_from_bytes((password or ""))
		running:send_request({ size }, "open " .. hex, OPEN_MS, function(answer, stops)
			--: is(answer, Optional(message.Message)); is(stops, Optional(String))
			local numbers = answer and answer.numbers
			local count = numbers and numbers[2] or 0
			if numbers and numbers[1] == 1 and count >= 1 and count <= MOST_PAGES then return told({ process = running, file = own }, count, nil, false) end
			running:close()
			own:close()
			if not numbers then return told(nil, 0, stops or "the reader process failed", false) end
			if numbers[1] == 1 then return told(nil, 0, count == 0 and "it has no pages" or "it has too many pages", false) end
			told(nil, 0, count == NO_PDF and "it isn't a PDF file, or it's damaged" or "it's damaged, or its encryption isn't supported", count == PASSWORD)
		end)
	end

	local function document(path, password, fonts, first, count)
		--: is(path, String); is(password, Optional(String)); is(fonts, List(Font)); is(first, Started); is(count, Number)
		--: returns(Document)
		-- turn: how many processes there were. bad: the pages that ended one of them, which aren't asked for again.
		local running, turn, is_closed, is_busy, is_starting = first, 1, false, false, false
		local bad, questions, hear = {}, {}, function() end --: is(bad, Map(Number, String)); is(questions, List(Question))
		local lost = nil --: is(lost, Optional(String))

		local function fetch(at, into)
			--: is(at, Number); is(into, memories.Bytes)
			--: returns()
			if not running.process:read_from_shared_memory(at, into) then error("it has less than it says", 0) end
		end
		local function numbers_of(size)
			--: is(size, Number)
			--: returns(memories.Doubles)
			local out = memory.Doubles(math.max(1, size))
			if size > 0 then fetch(0, out:subarray(0, size):bytes()) end
			return out
		end
		local function text_of(at, size)
			--: is(at, Number); is(size, Number)
			--: returns(String)
			if size == 0 then return "" end
			local room = memory.Bytes(size)
			fetch(at, room)
			return room:text(0, size)
		end

		local function next_one()
			--: returns()
			local question = questions[1]
			if not question or is_closed or is_busy or is_starting then return end
			table.remove(questions, 1)
			local page, stops = question.page, lost
			local why = stops or page and bad[page]
			if question.turn and question.turn ~= turn then why = "it was asked for too late" end
			if why then
				question.answered(nil, why)
				return next_one()
			end
			is_busy = true
			running.process:send_request(question.numbers, question.text, question.most_ms, function(answer, trouble)
				--: is(answer, Optional(message.Message)); is(trouble, Optional(String))
				if is_closed then return end
				is_busy = false
				local ended = running.process:find_exit_error_message()
				if ended then
					-- What it showed until then stays, and the next question gets another process.
					if page then bad[page] = ended end
					is_starting = true
					running.file:close()
					begin(path, password, fonts, function(new, new_count, no)
						is_starting = false
						if is_closed then
							if new then
								new.process:close()
								new.file:close()
							end
							return
						end
						if new and new_count == count and (page or turn < 3) then
							running, turn = new, turn + 1
							hear()
						else
							if new then
								new.process:close()
								new.file:close()
							end
							lost = no or ended
						end
						next_one()
					end)
				end
				local ok, no = pcall(function()
					question.answered(answer and answer.numbers, trouble)
				end)
				-- Only what is wrong in the answer itself comes until here.
				if not ok then question.answered(nil, no) end
				next_one()
			end)
		end
		local function ask(question)
			--: is(question, Question)
			--: returns()
			questions[#questions + 1] = question
			-- Never while the one who asks is still at it.
			if #questions == 1 then o.wake(next_one, o.now_ms()) end
		end

		-- The first `known` sizes, two numbers each.
		local sizes, known = {}, 0 --: is(sizes, List(Number))
		local function ask_sizes()
			--: returns()
			ask({ numbers = { known }, text = "sizes", most_ms = PAGE_MS, page = nil, turn = nil, answered = function(answer)
				local more = answer and answer[1] or 0
				if more < 1 or known + more > count then return end
				local all = numbers_of(more * 2)
				for i = 0, more * 2 - 1 do
					local value = all:get(i)
					sizes[#sizes + 1] = value > 0 and value <= MOST_SIZE and value or i % 2 == 0 and USUAL_W or USUAL_H
				end
				known = known + more
				hear()
				if known < count then ask_sizes() end
			end })
		end
		ask_sizes()

		local function on_page(page, word, more, told, take)
			--: is(page, Number); is(word, String); is(more, List(Number)); is(told, Function({ String }, {})); is(take, Function({ List(Number) }, {}))
			--: returns()
			local numbers = { page - 1 } --: is(numbers, List(Number))
			for _, one in ipairs(more) do numbers[#numbers + 1] = one end
			ask({ numbers = numbers, text = word, most_ms = PAGE_MS, page = page, turn = nil, answered = function(answer, why)
				if answer then take(answer) else told(why or WRONG) end
			end })
		end

		local function target_of(number)
			--: is(number, Number)
			--: returns(Optional(Target))
			return number >= 0 and { number = number, turn = turn } or nil
		end

		-- Takes the texts one after the other whose sizes are the numbers at `size_at` of each entry of `wide` numbers.
		local function entries_of(answer, most, wide, size_at, add)
			--: is(answer, List(Number)); is(most, Number); is(wide, Number); is(size_at, Number); is(add, Function({ memories.Doubles, Number, String }, {}))
			--: returns()
			local how_many, text_size = answer[1] or -1, answer[2] or -1
			if how_many < 0 or how_many > most or text_size < 0 or text_size > MOST_TEXT then error(WRONG, 0) end
			local all = numbers_of(how_many * wide)
			local text, at = text_of(how_many * wide * 8, text_size), 0
			for i = 0, how_many - 1 do
				local size = all:get(i * wide + size_at)
				if not (size >= 0 and size % 1 == 0 and at + size <= text_size) then error(WRONG, 0) end
				local one = text:sub(at + 1, at + size)
				if not json.is_utf8(one) then one = one:gsub("[\128-\255]", "?") end
				add(all, i * wide, one)
				at = at + size
			end
		end
		local function part(value)
			--: is(value, Number)
			--: returns(Number)
			return value >= 0 and value <= 1 and value or value > 1 and 1 or 0
		end

		local no_letters = { codes = {}, is_soft = {}, boxes = memory.Doubles(1) } --: is(no_letters, Letters)
		local own = { count = count, no_letters = no_letters, size = function(page)
			local at = math.min(page, known) * 2 - 1
			return sizes[at] or USUAL_W, sizes[at + 1] or USUAL_H
		end, set_change_callback = function(new) hear = new end, tile = function(page, w, h, x, y, tile_w, tile_h, told)
			on_page(page, "tile", { w, h, x, y, tile_w, tile_h }, function(why) told(nil, why) end, function(answer)
				if answer[1] ~= tile_w or answer[2] ~= tile_h then return told(nil, WRONG) end
				local px = memory.UInt32s(tile_w * tile_h)
				if not running.process:read_from_shared_memory(0, px:bytes()) then return told(nil, WRONG) end
				-- Whether every pixel is opaque is what the draw code takes from it, so it's made certain.
				for i = 0, tile_w * tile_h - 1 do px:set(i, px:get(i) % 0x1000000 + 0xFF000000) end
				told({ pixels = px, width = tile_w, height = tile_h }, nil)
			end)
		end, text = function(page, told)
			on_page(page, "text", {}, function(why) told(nil, why) end, function(answer)
				local how_many = answer[1] or -1
				if how_many < 0 or how_many > MOST_LETTERS then return told(nil, WRONG) end
				local all, codes, is_soft, boxes = numbers_of(how_many * 5), {}, {}, memory.Doubles(math.max(1, how_many * 4)) --: is(codes, List(Number)); is(is_soft, List(Boolean))
				for i = 0, how_many - 1 do
					local value = all:get(i * 5)
					if not (value >= 0 and value < 2 * SOFT and value % 1 == 0) then return told(nil, WRONG) end
					local code = value % GENERATED
					-- What isn't a character: surrogates, controls that no line needs, and beyond the end.
					if code > 0x10FFFF or code >= 0xD800 and code < 0xE000 or code < 32 and code ~= 10 and code ~= 13 and code ~= 9 then code = 0xFFFD end
					codes[i + 1], is_soft[i + 1] = code, value >= SOFT
					for k = 0, 3 do boxes:set(i * 4 + k, part(all:get(i * 5 + 1 + k))) end
				end
				told({ codes = codes, is_soft = is_soft, boxes = boxes }, nil)
			end)
		end, words = function(first_page, told)
			on_page(first_page, "words", {}, function(why) told(nil, why) end, function(answer)
				local out = {} --: is(out, List(String))
				entries_of(answer, count - first_page + 1, 1, 0, function(_, _, text) out[#out + 1] = text end)
				told(out, nil)
			end)
		end, links = function(page, told)
			on_page(page, "links", {}, function(why) told(nil, why) end, function(answer)
				local out = {} --: is(out, List(Link))
				entries_of(answer, MOST_LINKS, 6, 5, function(all, at, address)
					out[#out + 1] = { left = part(all:get(at)), top = part(all:get(at + 1)), right = part(all:get(at + 2)), bottom = part(all:get(at + 3)), address = address ~= "" and address or nil,
						target = target_of(all:get(at + 4)) }
				end)
				told(out, nil)
			end)
		end, outline = function(told)
			ask({ numbers = {}, text = "outline", most_ms = OPEN_MS, page = nil, turn = nil, answered = function(answer, why)
				if not answer then return told(nil, why) end
				local out = {} --: is(out, List(Entry))
				entries_of(answer, MOST_ENTRIES, 3, 2, function(all, at, title)
					local depth = all:get(at)
					out[#out + 1] = { title = title, depth = depth >= 0 and depth <= 64 and math.floor(depth) or 0, target = target_of(all:get(at + 1)) }
				end)
				told(out, nil)
			end })
		end, target = function(target, told)
			ask({ numbers = { target.number }, text = "target", most_ms = PAGE_MS, page = nil, turn = target.turn, answered = function(answer)
				local page = answer and answer[1]
				if not answer or not page or page < 0 or page >= count then return told(nil, nil) end
				told(page + 1, answer[2] == 1 and part((answer[4] or 0) / 1e6) or 0)
			end })
		end, close = function()
			if is_closed then return end
			is_closed = true
			o.wake(next_one, nil)
			running.process:close()
			-- It's closed already if another process is being started.
			if not is_starting then running.file:close() end
		end }
		--: is(own, Document)
		return own
	end

	local reader = { open = function(path, password, fonts, told)
		begin(path, password, fonts, function(started, count, why, needs_password)
			if not started then return told(nil, why, needs_password) end
			told(document(path, password, fonts, started, count), nil, false)
		end)
	end }
	--: is(reader, Reader)
	return reader
end

return M
