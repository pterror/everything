-- What terminals.terminal has as bytes, for terminals that are in another process: terminals.server and terminals.client. Fields one after the other, each a text with
-- its length before it, as anything can be in them. Both sides are of the same program, which their first message says (VERSION), so nothing says which field is which.
--
--   wire.out() -> an Out: text(s), number(n), flag(b); bytes(): all of it. wire.from(bytes) -> a From: text(), number(), flag(): the next one, or an error if it isn't that
--   put_NAME(out, value, ...), take_NAME(from, ...) -> value, for each type
--   wire.sent(), wire.got(): what one side knows that the other has, so that a Screen goes with only the rows that are different: for one follower each
local results = require("results")
local terminal = require("terminals.terminal")

local M = {}

-- To be counted up whenever something here is different.
M.VERSION = "pdog terminals 1"

--: Sent = { rows = Map(terminal.Row, Number), pictures = Map(terminal.PictureData, Number), last = Number }
--: Got = { rows = Map(Number, terminal.Row), pictures = Map(Number, terminal.PictureData) }

local concat = table.concat

local Out = {}
Out.__index = Out

function M.create_writer()
	--: returns(Out)
	local self = setmetatable({ parts = {} }, Out)
	--: is(self.parts, List(String))
	return self
end

function Out:text(text)
	--: is(text, String)
	--: returns()
	local parts = self.parts
	parts[#parts + 1] = #text .. ":"
	parts[#parts + 1] = text
end
function Out:number(number)
	--: is(number, Number)
	--: returns()
	self:text(("%.17g"):format(number))
end
function Out:flag(is_so)
	--: is(is_so, Boolean)
	--: returns()
	self:text(is_so and "1" or "0")
end
function Out:bytes()
	--: returns(String)
	return concat(self.parts)
end

-- "" for nil, as no number is that.
function Out:maybe(number)
	--: is(number, Optional(Number))
	--: returns()
	self:text(number and ("%.17g"):format(number) or "")
end

local From = {}
From.__index = From

function M.create_reader(bytes)
	--: is(bytes, String)
	--: returns(From)
	return setmetatable({ all = bytes, at = 1 }, From)
end

function From:text()
	--: returns(String)
	local count, after = self.all:match("^(%d+):()", self.at)
	local size, from = tonumber(count), tonumber(after)
	if not size or not from or from + size - 1 > #self.all then error("this isn't what was expected", 0) end
	self.at = from + size
	return self.all:sub(from, from + size - 1)
end
function From:number()
	--: returns(Number)
	return tonumber(self:text()) or error("this isn't a number", 0)
end
function From:maybe()
	--: returns(Optional(Number))
	local text = self:text()
	if text == "" then return nil end
	return tonumber(text) or error("this isn't a number", 0)
end
function From:flag()
	--: returns(Boolean)
	return self:text() == "1"
end
function From:one_of(all)
	--: is(all, Map(String, T))
	--: returns(T)
	return all[self:text()] or error("this isn't one of those there are", 0)
end
function From:is_at_end() return self.at > #self.all end


local UNDERLINES = { none = "none", single = "single", double = "double", curly = "curly", dotted = "dotted", dashed = "dashed" }
--: is(UNDERLINES, Map(String, terminal.Underline))
local MARKS = { prompt = "prompt", typed = "typed", output = "output", ended = "ended" }
--: is(MARKS, Map(String, terminal.MarkKind))
local PICTURES = { png = "png", rgb = "rgb", rgba = "rgba" }
--: is(PICTURES, Map(String, terminal.PictureKind))
local SHAPES = { block = "block", underline = "underline", bar = "bar" }
--: is(SHAPES, Map(String, terminal.CursorShape))
local AWAITED = { ["a command"] = "a command", ["a password"] = "a password" }
--: is(AWAITED, Map(String, terminal.Awaited))
local STATES = { going = "going", failed = "failed", paused = "paused" }
--: is(STATES, Map(String, terminal.WayState))
local BUTTONS = { left = "left", middle = "middle", right = "right" }
--: is(BUTTONS, Map(String, terminal.Button))
local POINTS = { press = "press", release = "release", move = "move", wheel_up = "wheel_up", wheel_down = "wheel_down", wheel_left = "wheel_left", wheel_right = "wheel_right" }
--: is(POINTS, Map(String, terminal.PointKind))

function M.put_list(out, list, put)
	--: is(out, Out)
	--: is(list, List(T))
	--: is(put, Function({ Out, T }, {}))
	--: returns()
	out:number(#list)
	for _, one in ipairs(list) do put(out, one) end
end
local put_list = M.put_list
function M.take_list(from, take)
	--: is(from, From)
	--: is(take, Function({ From }, { T }))
	--: returns(List(T))
	local list = {}
	--: is(list, List(T))
	for i = 1, from:number() do list[i] = take(from) end
	return list
end
local take_list = M.take_list

local function put_color(out, color)
	--: is(out, Out)
	--: is(color, Optional(terminal.Color))
	--: returns()
	if not color then out:text("")
	elseif color.discriminator == "numbered" then out:text(("%d"):format(color.number))
	else out:text(("#%02x%02x%02x"):format(color.red, color.green, color.blue)) end
end
local function take_color(from)
	--: is(from, From)
	--: returns(Optional(terminal.Color))
	local text = from:text()
	if text == "" then return nil end
	local red, green, blue = text:match("^#(%x%x)(%x%x)(%x%x)$")
	if red then return { discriminator = "exact", red = tonumber(red, 16) or 0, green = tonumber(green or "", 16) or 0, blue = tonumber(blue or "", 16) or 0 } end
	return { discriminator = "numbered", number = tonumber(text) or 0 }
end

local function put_look(out, look)
	--: is(out, Out)
	--: is(look, terminal.Look)
	--: returns()
	local function sign(is_so, letter)
		--: is(is_so, Boolean)
		--: is(letter, String)
		--: returns(String)
		return is_so and letter or ""
	end
	out:text(sign(look.is_bold, "b") .. sign(look.is_faint, "f") .. sign(look.is_italic, "i") .. sign(look.is_blinking, "k") .. sign(look.is_inverse, "v") .. sign(look.is_hidden, "h")
		.. sign(look.is_struck, "s") .. sign(look.is_overlined, "o"))
	out:text(look.underline)
	put_color(out, look.text_color)
	put_color(out, look.back_color)
	put_color(out, look.underline_color)
	out:text(look.link or "")
end
local function take_look(from)
	--: is(from, From)
	--: returns(terminal.Look)
	local signs = from:text()
	local function has(letter)
		--: is(letter, String)
		--: returns(Boolean)
		return signs:find(letter, 1, true) ~= nil
	end
	local underline, text_color, back_color, underline_color, link = from:one_of(UNDERLINES), take_color(from), take_color(from), take_color(from), from:text()
	return { is_bold = has("b"), is_faint = has("f"), is_italic = has("i"), is_blinking = has("k"), is_inverse = has("v"), is_hidden = has("h"), is_struck = has("s"), is_overlined = has("o"),
		underline = underline, text_color = text_color, back_color = back_color, underline_color = underline_color, link = link ~= "" and link or nil }
end

local function put_stretch(out, one)
	--: is(out, Out)
	--: is(one, terminal.Stretch)
	--: returns()
	out:text(one.text)
	out:number(one.column)
	out:number(one.cells_per_character)
	out:flag(one.is_one_character)
	put_look(out, one.look)
end
local function take_stretch(from)
	--: is(from, From)
	--: returns(terminal.Stretch)
	local text, column, cells, is_one, look = from:text(), from:number(), from:number(), from:flag(), take_look(from)
	return { text = text, column = column, cells_per_character = cells, is_one_character = is_one, look = look }
end

local function put_mark(out, mark)
	--: is(out, Out)
	--: is(mark, terminal.Mark)
	--: returns()
	out:text(mark.discriminator)
	out:number(mark.column)
	out:maybe(mark.exit_code)
end
local function take_mark(from)
	--: is(from, From)
	--: returns(terminal.Mark)
	local is, column, code = from:one_of(MARKS), from:number(), from:maybe()
	return { discriminator = is, column = column, exit_code = code }
end

function M.put_line(out, line)
	--: is(out, Out)
	--: is(line, terminal.Line)
	--: returns()
	put_list(out, line.stretches, put_stretch)
	out:number(line.columns)
	put_list(out, line.marks, put_mark)
end
function M.take_line(from)
	--: is(from, From)
	--: returns(terminal.Line)
	local stretches, columns, marks = take_list(from, take_stretch), from:number(), take_list(from, take_mark)
	return { stretches = stretches, columns = columns, marks = marks }
end

function M.create_sent_state()
	--: returns(Sent)
	return { rows = {}, pictures = {}, last = 0 }
end
function M.create_received_state()
	--: returns(Got)
	return { rows = {}, pictures = {} }
end

local function put_ending(out, ending)
	--: is(out, Out)
	--: is(ending, Optional(terminal.ExitStatus))
	--: returns()
	if not ending then return out:text("") end
	out:text(ending.discriminator)
	if ending.discriminator == "returned" then out:number(ending.exit_code) elseif ending.discriminator == "was ended" then out:number(ending.signal) else out:text(ending.error_message) end
end
local function take_ending(from)
	--: is(from, From)
	--: returns(Optional(terminal.ExitStatus))
	local is = from:text()
	if is == "" then return nil end
	if is == "returned" then return { discriminator = "returned", exit_code = from:number() } end
	if is == "was ended" then return { discriminator = "was ended", signal = from:number() } end
	return { discriminator = "unclear", error_message = from:text() }
end

function M.put_screen(out, screen, sent)
	--: is(out, Out)
	--: is(screen, terminal.Screen)
	--: is(sent, Sent)
	--: returns()
	local rows, pictures = {}, {}
	--: is(rows, Map(terminal.Row, Number)); is(pictures, Map(terminal.PictureData, Number))
	out:number(screen.columns)
	out:number(#screen.rows)
	for _, row in ipairs(screen.rows) do
		local known = sent.rows[row]
		if known then
			rows[row] = known
			for _, one in ipairs(row.pictures) do pictures[one.data] = sent.pictures[one.data] end
			out:number(known)
		else
			sent.last = sent.last + 1
			rows[row] = sent.last
			-- One that is new: its number is below 0.
			out:number(-sent.last)
			put_list(out, row.stretches, put_stretch)
			out:number(row.shown_columns)
			out:flag(row.goes_on)
			put_list(out, row.marks, put_mark)
			put_list(out, row.pictures, function(_, one)
				out:number(one.column) out:number(one.columns) out:number(one.rows)
				out:number(one.part.x) out:number(one.part.y) out:number(one.part.width) out:number(one.part.height)
				out:number(one.shift_x_pixels) out:number(one.shift_y_pixels) out:flag(one.is_below_text)
				local data = one.data
				local own = pictures[data] or sent.pictures[data]
				if own then out:number(own) else
					sent.last = sent.last + 1
					own = sent.last
					out:number(-own)
					out:text(data.kind) out:number(data.width) out:number(data.height) out:text(data.bytes)
				end
				pictures[data] = own
			end)
		end
	end
	sent.rows, sent.pictures = rows, pictures
	local cursor, progress = screen.cursor, screen.progress
	out:flag(cursor ~= nil)
	if cursor then out:number(cursor.column) out:number(cursor.row) out:text(cursor.shape) out:flag(cursor.blinks) end
	out:text(screen.title)
	out:text(screen.directory)
	out:flag(screen.is_whole_page)
	out:flag(screen.takes_pointer)
	out:flag(screen.takes_wheel)
	out:flag(screen.knows_pasting)
	out:maybe(screen.colors.text)
	out:maybe(screen.colors.back)
	out:maybe(screen.colors.cursor)
	put_list(out, screen.colors.palette, function(_, one) out:number(one.number) out:number(one.red_green_blue) end)
	out:text(screen.waits_for or "")
	out:flag(progress ~= nil)
	if progress then out:text(progress.state) out:maybe(progress.percent) end
	put_ending(out, screen.ending)
end

function M.take_screen(from, got)
	--: is(from, From)
	--: is(got, Got)
	--: returns(terminal.Screen)
	local list, rows, pictures = {}, {}, {}
	--: is(list, List(terminal.Row)); is(rows, Map(Number, terminal.Row)); is(pictures, Map(Number, terminal.PictureData))
	-- What a row that stays has in it stays, too.
	local numbers = {}
	--: is(numbers, Map(terminal.PictureData, Number))
	for number, data in pairs(got.pictures) do numbers[data] = number end
	local function take_picture()
		--: returns(terminal.Picture)
		local column, columns, count = from:number(), from:number(), from:number()
		local x, y, width, height = from:number(), from:number(), from:number(), from:number()
		local shift_x, shift_y, is_below, number = from:number(), from:number(), from:flag(), from:number()
		local data = pictures[number] or got.pictures[number]
		if number < 0 then
			local kind, own_width, own_height, bytes = from:one_of(PICTURES), from:number(), from:number(), from:text()
			local new_one = { kind = kind, width = own_width, height = own_height, bytes = bytes } --: is(new_one, terminal.PictureData)
			data, number = new_one, -number
		end
		if not data then error("this picture isn't here", 0) end
		pictures[number] = data
		return { column = column, columns = columns, rows = count, part = { x = x, y = y, width = width, height = height }, shift_x_pixels = shift_x, shift_y_pixels = shift_y, is_below_text = is_below, data = data }
	end
	local columns = from:number()
	for y = 1, from:number() do
		local number = from:number()
		local row = rows[number] or got.rows[number]
		if number < 0 then
			local stretches, shown, goes_on, marks, placed = take_list(from, take_stretch), from:number(), from:flag(), take_list(from, take_mark), take_list(from, take_picture)
			local new_one = { stretches = stretches, shown_columns = shown, goes_on = goes_on, marks = marks, pictures = placed } --: is(new_one, terminal.Row)
			row, number = new_one, -number
		elseif row then
			for _, one in ipairs(row.pictures) do
				local own = numbers[one.data]
				if own then pictures[own] = one.data end
			end
		end
		if not row then error("this row isn't here", 0) end
		list[y], rows[number] = row, row
	end
	got.rows, got.pictures = rows, pictures
	local cursor, progress = nil, nil
	--: is(cursor, Optional(terminal.Cursor)); is(progress, Optional(terminal.Progress))
	if from:flag() then
		local column, row, shape, blinks = from:number(), from:number(), from:one_of(SHAPES), from:flag()
		cursor = { column = column, row = row, shape = shape, blinks = blinks }
	end
	local title, directory, is_whole_page, takes_pointer, takes_wheel, knows_pasting = from:text(), from:text(), from:flag(), from:flag(), from:flag(), from:flag()
	local text, back, of_cursor = from:maybe(), from:maybe(), from:maybe()
	local palette = take_list(from, function()
		local number, color = from:number(), from:number()
		local one = { number = number, red_green_blue = color } --: is(one, terminal.PaletteColor)
		return one
	end)
	local waits_for = AWAITED[from:text()]
	if from:flag() then
		local state, percent = from:one_of(STATES), from:maybe()
		progress = { state = state, percent = percent }
	end
	return { columns = columns, rows = list, cursor = cursor, title = title, directory = directory, is_whole_page = is_whole_page, takes_pointer = takes_pointer, takes_wheel = takes_wheel,
		knows_pasting = knows_pasting, colors = { text = text, back = back, cursor = of_cursor, palette = palette }, waits_for = waits_for, progress = progress, ending = take_ending(from) }
end

function M.put_happening(out, one, sent)
	--: is(out, Out)
	--: is(one, terminal.Happening)
	--: is(sent, Sent)
	--: returns()
	out:text(one.discriminator)
	if one.discriminator == "seen" then M.put_screen(out, one.screen, sent)
	elseif one.discriminator == "notified" then
		out:text(one.title)
		out:text(one.text)
	elseif one.discriminator == "command ended" then out:maybe(one.exit_code)
	elseif one.discriminator == "wants to copy" then out:text(one.text)
	else return end
end
function M.take_happening(from, got)
	--: is(from, From)
	--: is(got, Got)
	--: returns(terminal.Happening)
	local is = from:text()
	if is == "seen" then return { discriminator = "seen", screen = M.take_screen(from, got) } end
	if is == "notified" then
		local title, text = from:text(), from:text()
		return { discriminator = "notified", title = title, text = text }
	end
	if is == "command ended" then return { discriminator = "command ended", exit_code = from:maybe() } end
	if is == "wants to copy" then return { discriminator = "wants to copy", text = from:text() } end
	return { discriminator = "rang" }
end

function M.put_press(out, press)
	--: is(out, Out)
	--: is(press, terminal.Press)
	--: returns()
	local key = press.key
	out:text(key.discriminator)
	if key.discriminator == "named" then out:text(key.name) else out:text(key.text) end
	out:flag(press.has_shift) out:flag(press.has_ctrl) out:flag(press.has_alt) out:flag(press.has_super)
end
function M.take_press(from)
	--: is(from, From)
	--: returns(terminal.Press)
	local key = nil --: is(key, Optional(terminal.Key))
	if from:text() == "named" then key = { discriminator = "named", name = from:one_of(terminal.TERMINAL_KEY_NAMES_BY_KEY_NAME) } else key = { discriminator = "character", text = from:text() } end
	local has_shift, has_ctrl, has_alt, has_super = from:flag(), from:flag(), from:flag(), from:flag()
	return { key = key, has_shift = has_shift, has_ctrl = has_ctrl, has_alt = has_alt, has_super = has_super }
end

function M.put_point(out, point)
	--: is(out, Out)
	--: is(point, terminal.Point)
	--: returns()
	out:text(point.discriminator)
	out:text(point.button or "")
	out:number(point.column) out:number(point.row) out:number(point.x) out:number(point.y)
	out:flag(point.has_shift) out:flag(point.has_ctrl) out:flag(point.has_alt)
end
function M.take_point(from)
	--: is(from, From)
	--: returns(terminal.Point)
	local is, button, column, row, x, y = from:one_of(POINTS), BUTTONS[from:text()], from:number(), from:number(), from:number(), from:number()
	local has_shift, has_ctrl, has_alt = from:flag(), from:flag(), from:flag()
	return { discriminator = is, button = button, column = column, row = row, x = x, y = y, has_shift = has_shift, has_ctrl = has_ctrl, has_alt = has_alt }
end

function M.put_size(out, size)
	--: is(out, Out)
	--: is(size, terminal.Size)
	--: returns()
	out:number(size.columns) out:number(size.rows) out:maybe(size.cell_width_pixels) out:maybe(size.cell_height_pixels)
end
function M.take_size(from)
	--: is(from, From)
	--: returns(terminal.Size)
	local columns, rows, width, height = from:number(), from:number(), from:maybe(), from:maybe()
	return { columns = columns, rows = rows, cell_width_pixels = width, cell_height_pixels = height }
end

function M.put_new(out, new)
	--: is(out, Out)
	--: is(new, terminal.NewTerminal)
	--: returns()
	out:text(new.name)
	put_list(out, new.program_and_arguments, function(_, word) out:text(word) end)
	out:text(new.directory)
	put_list(out, new.environment, function(_, one) out:text(one.name) out:text(one.value) end)
	M.put_size(out, new.size)
	put_list(out, new.unclear_codes, function(_, one) out:number(one.exit_code) out:text(one.why) end)
end
function M.take_new(from)
	--: is(from, From)
	--: returns(terminal.NewTerminal)
	local name, words, directory = from:text(), take_list(from, function() return from:text() end), from:text()
	local environment = take_list(from, function()
		local own, value = from:text(), from:text()
		local one = { name = own, value = value } --: is(one, terminal.Variable)
		return one
	end)
	local size = M.take_size(from)
	local codes = take_list(from, function()
		local code, why = from:number(), from:text()
		local one = { exit_code = code, why = why } --: is(one, terminal.UnclearCode)
		return one
	end)
	return { name = name, program_and_arguments = words, directory = directory, environment = environment, size = size, unclear_codes = codes }
end

-- What became of something, except for the value, which comes after it if it is "done".
function M.put_trouble(out, trouble)
	--: is(out, Out)
	--: is(trouble, results.ErrorResult)
	--: returns()
	out:text(trouble.discriminator)
	if trouble.discriminator == "not now" then
		out:text(trouble.error_message)
		out:maybe(trouble.retry_after_ms)
	elseif trouble.discriminator == "stopped" then return
	else out:text(trouble.error_message) end
end
-- nil: it's done.
function M.take_trouble(from)
	--: is(from, From)
	--: returns(Optional(results.ErrorResult))
	local is = from:text()
	if is == "done" then return nil end
	if is == "failed" then return { discriminator = "failed", error_message = from:text() } end
	if is == "unclear" then return { discriminator = "unclear", error_message = from:text() } end
	if is == "stopped" then return { discriminator = "stopped" } end
	local why, again = from:text(), from:maybe()
	return { discriminator = "not now", error_message = why, retry_after_ms = again }
end

return M
