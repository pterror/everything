-- What a program in a terminal shows, as a part of a UI that is drawn by ourselves (ui.elements), wherever that stands and as often as somebody wants. The program runs on without it.
--
--   part.new(terminal, options) -> Part. options: style, colors: as terminals.cell_renderer has them. kept: ui.persistent_state's, for time. picture(data): the pixels of a picture (part.pixels), nil: none are shown.
--     said(what): what happened, for whoever has put it there; nothing of it has been done yet
--   part:create_element(key, grows) -> the element. grows: it is as high as the terminal; else the terminal gets as many rows and columns as there's room for, once it's shown and each time
--     that somebody uses it, as others can look at the same one with another size. ui.window_renderer takes a Part as it is
--   part:ask(): it wants the keyboard, until it has it
--   part:state() -> State: trouble: why it isn't known at the moment what is shown. Whoever calls it inside changes.reading is told when it's another
--   part.scroll_bar_state: a scroll bar's (ui.bar). part.searchable_content: for ui.search, which ui.window_renderer opens with Ctrl+F: all that scrolled away, too
--   part:close(): it looks no more
--   Said.discriminator, besides what terminals.terminal has:
--     "ended": its program. "waits": waits_for
--     "wants to open": a link that a person has followed. The text on it can say anything, so show them the address first
--     "would run lines": the program couldn't tell what is pasted from typing, so each line would be run: paste_anyway() does it
--     "did not arrive": why: what was typed or pasted
-- While something is searched, all stands still, until somebody types to the program again.
-- After the program's end, no key is kept from whoever shows this. Ctrl+F searches, unless a program has all of the screen, which then gets it as any other key. All other keys are the program's, but those with Super, Ctrl+Shift+C and Ctrl+Shift+V, Ctrl+Insert and Shift+Insert, the menu key, and Ctrl+Tab and Ctrl+Shift+Tab, which go to the next element, as in GTK's
-- texts. Shift with Page Up, Page Down, Home and End looks at what scrolled away, unless a program has all of the screen. The pointer selects text if the program doesn't
-- want it, or with Shift; Ctrl with a press follows a link.
-- While somebody looks at what scrolled away, all stands still. What ran by while that was fetched can be missing between it and the screen, or be there twice.
local arranges = require("ui.layout_functions")
local bars = require("ui.bar")
local changes = require("object_store.change_tracking")
local controls = require("ui.control")
local display = require("draw.display_list")
local drawing = require("terminals.cell_renderer")
local elements = require("ui.elements")
local keeping = require("ui.persistent_state")
local looks = require("terminals.looks")
local memories = require("bind.memory")
local search_folding = require("unicode.search_folding")
local pixel_images = require("draw.pixel_image")
local results = require("results")
local rows = require("terminals.cell_rows")
local searching = require("ui.search")
local terminals = require("terminals.terminal")
local timers = require("ui.timer")

local M = {}

local abs, ceil, floor, max, min = math.abs, math.ceil, math.floor, math.max, math.min

--: local Terminal = terminals.Terminal
--: local Screen = terminals.Screen
--: local Row = terminals.Row
--: Ended = { discriminator = "ended", exit_result = terminals.ExitStatus }
--: Waits = { discriminator = "waits", waits_for = terminals.Awaited }
--: WantsToOpen = { discriminator = "wants to open", address = results.Content(String) }
--: WouldRunLines = { discriminator = "would run lines", text = results.Content(String), paste_anyway = Function({}, {}) }
--: DidNotArrive = { discriminator = "did not arrive", error_message = String }
--: Said = OneOf(terminals.Rang, terminals.Notified, terminals.CommandEnded, terminals.WantsToCopy, Ended, Waits, WantsToOpen, WouldRunLines, DidNotArrive)
--: Options = { style = drawing.Style, colors = drawing.Colors, ui_state = keeping.UiState, picture = Optional(Function({ terminals.PictureData }, { Optional(pixel_images.PixelImage) })), on_event = Function({ Said }, {}) }
--: is_data_type(Options)
--: State = { title = String, directory = String, waits_for = Optional(terminals.Awaited), progress = Optional(terminals.Progress), ending = Optional(terminals.ExitStatus), trouble = Optional(String) }
-- row: 1 is the first of the screen, 0 the last that scrolled away. column: how many are before it
--: Place = { row = Number, column = Number }
-- from: where it began. What is selected lies between both, whichever is first. by: "character", "word" or "line"
-- What was looked for and is there. from, to: the first and the last character's columns; last_row: where it ends, if it goes on in further rows
--: Hit = { row = Number, from = Number, last_row = Number, to = Number }
--: Selection = { from = Place, to = Place }
-- What a row was drawn with. stamp: another number whenever that is another
--: Seen = { row = Optional(Row), shown = drawing.Shown, stamp = Number, version = Number }
--: Image = { x = Number, y = Number, w = Number, h = Number, own_x = Number, own_y = Number, own_w = Number, own_h = Number, image = pixel_images.PixelImage }
--: Layer = { boxes = List(Image), draw = elements.DrawFunction }
--: Known = { image = pixel_images.PixelImage, number = Number }

-- How far a wheel scrolls for each time that a program is told of it, logical pixels.
local WHEEL = 54
local WHOLE = arranges.create_padded_layout(0, 0)
local SIZE_MS, DRAG_MS = 60, 50
-- How many rows more than are seen are fetched.
local AHEAD = 200
local BUTTONS = { left = "left", middle = "middle", right = "right" }
--: is(BUTTONS, Map(String, terminals.Button))
local NONE = {}
--: is(NONE, List(drawing.Span))
local NO_ROW = { stretches = {}, shown_columns = 0, goes_on = false, marks = {}, pictures = {} }
--: is(NO_ROW, Row)
local AS_THEY_ARE = { text = nil, back = nil, cursor = nil, palette = {} }
--: is(AS_THEY_ARE, terminals.ChangedColors)

local Part = {}
Part.__index = Part

local function nothing() end
--: is(nothing, results.ResultCallback(results.NoValue))

local function say(self, said)
	--: is(self, Part); is(said, Said)
	--: returns()
	self.options.on_event(said)
end

-- What went by without the program getting it.
local function sent(self)
	--: is(self, Part)
	--: returns(results.ResultCallback(results.NoValue))
	return function(result)
		--: is(result, results.Result(results.NoValue))
		if result.discriminator ~= "failed" and result.discriminator ~= "unclear" then return end
		local missing = { discriminator = "did not arrive", error_message = results.error_message_from_result(result) }
		--: is(missing, DidNotArrive)
		say(self, missing)
	end
end

local function row_at(self, index)
	--: is(self, Part); is(index, Number)
	--: returns(Optional(Row))
	if index < 1 then return self.above[1 - index] end
	local screen = self.shown
	return screen and screen.rows[index]
end

local function unselect(self)
	--: is(self, Part)
	--: returns()
	if not self.selection then return end
	self.selection = nil
	self.changes:record_change("")
end

-- How many rows of the screen aren't seen as there's no room for them, and the first that is if nobody has scrolled.
local function first_live(self)
	--: is(self, Part)
	--: returns(Number)
	local screen = self.shown
	if not screen then return 1 end
	local last = max(1, #screen.rows - self.room_rows + 1)
	return screen.cursor and max(1, min(screen.cursor.row - self.room_rows + 1, last)) or last
end

-- How many rows are above the ones that are seen.
local function tell_bar(self)
	--: is(self, Part)
	--: returns()
	local first, screen = first_live(self), self.shown
	local all = #self.above + (screen and #screen.rows or 0)
	local from = #self.above + first - 1 - self.up
	self.scroll_bar_state:set_visible_range("", max(0, from / max(1, all)), min(1, (from + self.room_rows) / max(1, all)))
end

local function show(self, screen)
	--: is(self, Part); is(screen, Screen)
	--: returns()
	local selection, before = self.selection, self.shown
	self.shown = screen
	if selection and before ~= screen then
		for index = min(selection.from.row, selection.to.row), max(selection.from.row, selection.to.row) do
			if index >= 1 and (not before or before.rows[index] ~= screen.rows[index]) then self.selection = nil end
		end
	end
	tell_bar(self)
	self.changes:record_change("")
end

-- Whether what is seen is kept from changing under somebody.
local function is_still(self)
	--: is(self, Part)
	--: returns(Boolean)
	return self.up > 0 or self.finding ~= nil
end

local fetch, look_for_more

local function scroll_to(self, up)
	--: is(self, Part); is(up, Number)
	--: returns(Boolean)
	local was = self.up
	-- What is above the first row that is seen without scrolling is there in any case.
	local most = #self.above + first_live(self) - 1
	if up > most and not self.is_all then
		self.wanted_up = up
		fetch(self)
	end
	self.up = max(0, min(up, most))
	if self.up == was then return false end
	if not is_still(self) then
		local fetching = self.fetching
		self.turn = self.turn + 1
		if fetching then fetching.cancel() end
		self.above, self.more, self.is_all, self.wanted_up, self.fetching = {}, nil, false, 0, nil
		if self.latest then show(self, self.latest) end
	end
	tell_bar(self)
	self.changes:record_change("")
	return true
end

-- Some more of what has scrolled away, above what is there.
function fetch(self)
	--: is(self, Part)
	--: returns()
	local history = self.terminal.history
	if self.fetching or self.is_all or not history then return end
	local screen = self.shown
	if not screen then return end
	local columns = screen.columns
	local function got(result)
		--: is(result, results.Result(results.ListPage(terminals.Line)))
		--: returns()
		self.fetching = nil
		if result.discriminator ~= "done" then
			self.is_all = true
			if self.finding then look_for_more(self) end
			return
		end
		-- The screen that this ends at is the one of now, not that of when it was asked for.
		if #self.above == 0 and self.latest and not self.finding then show(self, self.latest) end
		for _, line in ipairs(result.value.items) do
			local list = rows.rows_of({ number = 0, stretches = line.stretches, columns = line.columns, marks = {}, pictures = {} }, columns, looks.plain())
			for i = #list, 1, -1 do
				local row = list[i]
				if row then
					local own = { stretches = rows.get_text_runs(row), shown_columns = rows.shown_columns(row), goes_on = i < #list, marks = {}, pictures = {} }
					--: is(own, Row)
					self.above[#self.above + 1] = own
				end
			end
		end
		self.more = result.value.list_more
		self.is_all = not self.more
		local wanted = self.wanted_up
		scroll_to(self, max(self.up, wanted))
		tell_bar(self)
		if self.finding then look_for_more(self) end
		if not self.is_all and (#self.above < wanted + AHEAD or self.finding) then return fetch(self) end
		-- Nothing had scrolled away. That can be another time.
		if not is_still(self) then
			self.above, self.more, self.is_all, self.wanted_up = {}, nil, false, 0
			tell_bar(self)
		end
	end
	-- It can be there before the call is over.
	local is_over, more, turn = false, self.more, self.turn
	local function told(result)
		--: is(result, results.Result(results.ListPage(terminals.Line)))
		is_over = true
		-- Nobody looks at that any more.
		if turn == self.turn then got(result) end
	end
	--: is(told, results.ResultCallback(results.ListPage(terminals.Line)))
	local fetching = more and more(told) or history.list_lines(told)
	if not is_over then self.fetching = fetching end
end

local function scroll(self, up)
	--: is(self, Part); is(up, Number)
	--: returns(Boolean)
	local wanted = self.up + up
	if up > 0 and self.fetching then
		self.wanted_up = max(self.wanted_up, wanted)
		return true
	end
	if up > 0 and not self.is_all and self.terminal.history and wanted + self.room_rows > #self.above then
		self.wanted_up = wanted
		fetch(self)
		return true
	end
	return scroll_to(self, wanted)
end

-- Its size ------------------------------------------------------------------------------------------------------------------------

local function ask_size(self)
	--: is(self, Part)
	--: returns()
	local w, h, drawn, screen, resize = self.w, self.h, self.drawn, self.latest, self.terminal.resize
	if self.grows or not resize or not screen or screen.ending or w <= 0 or h <= 0 then return end
	local columns, high = max(2, floor(w / drawn.cell_width + 0.001)), max(1, floor(h / drawn.cell_height + 0.001))
	if columns == screen.columns and high == #screen.rows then return end
	local size = { columns = columns, rows = high, cell_width_pixels = floor(drawn.cell_width + 0.5), cell_height_pixels = drawn.cell_height }
	--: is(size, terminals.Size)
	resize(size, nothing)
end

local function has_room(self, w, h)
	--: is(self, Part); is(w, Number); is(h, Number)
	--: returns()
	if w == self.w and h == self.h then return end
	local is_first = self.w == 0
	self.w, self.h = w, h
	local high = max(1, ceil(h / self.drawn.cell_height - 0.001))
	-- Everything that follows from it is done after the UI has been arranged.
	local before = self.sizing
	if before then self.options.ui_state:get_timer_queue():cancel_timer(before) end
	self.sizing = self.options.ui_state:get_timer_queue():schedule_after(is_first and 0 or SIZE_MS, function()
		self.sizing = nil
		if is_first or self.is_used then ask_size(self) end
	end)
	if high ~= self.room_rows then
		self.options.ui_state:get_timer_queue():schedule_after(0, function()
			self.room_rows = high
			tell_bar(self)
			self.changes:record_change("")
		end)
	end
end

-- Selecting -----------------------------------------------------------------------------------------------------------------------

local function place_at(self, x, y)
	--: is(self, Part); is(x, Number); is(y, Number)
	--: returns(Place)
	local drawn, screen = self.drawn, self.shown
	local index = self.first + floor(y / drawn.cell_height)
	index = max(1 - #self.above, min(index, screen and #screen.rows or 1))
	return { row = index, column = max(0, min(self.left + x / drawn.cell_width, screen and screen.columns or 1)) }
end

-- The column of a cell that is seen there, from 1.
local function column_at(self, place)
	--: is(self, Part); is(place, Place)
	--: returns(Number)
	local row, at, screen = row_at(self, place.row) or NO_ROW, floor(place.column) + 1, self.shown
	return self.drawn:column_at(row, min(at, screen and screen.columns or at))
end

-- Between which two columns it is nearest to.
local function edge_at(self, place)
	--: is(self, Part); is(place, Place)
	--: returns(Place)
	local column, row = column_at(self, place), row_at(self, place.row) or NO_ROW
	local is_back = self.drawn:place_of(row, column + 1) < self.drawn:place_of(row, column)
	local far = place.column % 1 >= 0.5
	return { row = place.row, column = column - (far ~= is_back and 0 or 1) }
end

-- Each character of a row, with the columns that it takes.
local function each(row, f)
	--: is(row, Row); is(f, Function({ String, Number, Number }, {}))
	--: returns()
	for _, stretch in ipairs(row.stretches) do
		local column = stretch.column
		for _, text in ipairs(rows.characters(stretch)) do
			f(text, column, column + stretch.cells_per_character - 1)
			column = column + stretch.cells_per_character
		end
	end
end

local function word_at(self, place)
	--: is(self, Part); is(place, Place)
	--: returns(Place, Place)
	local column, row = column_at(self, place), row_at(self, place.row) or NO_ROW
	local from, to, last, is_found = column, column, 0, false
	each(row, function(text, first, till)
		local is_apart = text:find("^[%s\"'`(){}%[%]<>|;,]$") ~= nil or first > last + 1
		if is_apart then
			if last < column then from = till + 1 end
			if first > column and not is_found then is_found = true end
		elseif not is_found then to = max(column, till) end
		last = till
	end)
	return { row = place.row, column = min(from, column) - 1 }, { row = place.row, column = to }
end

-- All rows of one line.
local function line_at(self, place)
	--: is(self, Part); is(place, Place)
	--: returns(Place, Place)
	local from, to = place.row, place.row
	while true do
		local before = row_at(self, from - 1)
		if not before or not before.goes_on then break end
		from = from - 1
	end
	while true do
		local row = row_at(self, to)
		if not row or not row.goes_on or not row_at(self, to + 1) then break end
		to = to + 1
	end
	local screen = self.shown
	return { row = from, column = 0 }, { row = to, column = screen and screen.columns or 0 }
end

local function in_order(selection)
	--: is(selection, Selection)
	--: returns(Place, Place)
	local from, to = selection.from, selection.to
	if from.row > to.row or from.row == to.row and from.column > to.column then return to, from end
	return from, to
end

local function select(self, from, to)
	--: is(self, Part); is(from, Place); is(to, Place)
	--: returns()
	local selection = { from = from, to = to }
	--: is(selection, Selection)
	self.selection = selection
	self.changes:record_change("")
end

function Part:selected_text()
	--: returns(Optional(String))
	local selection = self.selection
	if not selection then return nil end
	local from, to = in_order(selection)
	local out = {}
	--: is(out, List(String))
	for index = from.row, to.row do
		local row = row_at(self, index)
		if row then
			local text, last = {}, index == from.row and from.column or 0
			--: is(text, List(String))
			local till = index == to.row and to.column or math.huge
			each(row, function(one, first, own_last)
				if first <= last or own_last > till then return end
				text[#text + 1] = (" "):rep(first - last - 1) .. one
				last = own_last
			end)
			local own = table.concat(text)
			out[#out + 1] = row.goes_on and own or own:gsub(" +$", "")
			if index < to.row and not row.goes_on then out[#out + 1] = "\n" end
		end
	end
	local all = table.concat(out)
	return all ~= "" and all or nil
end

local function stop_drag(self)
	--: is(self, Part)
	--: returns()
	local timer = self.dragging
	if timer then self.options.ui_state:get_timer_queue():cancel_timer(timer) end
	self.dragging = nil
end

-- From where it began to there; beyond the edge it scrolls on.
local function extend(self, x, y)
	--: is(self, Part); is(x, Number); is(y, Number)
	--: returns()
	local start = self.start
	if not start then return end
	stop_drag(self)
	select(self, start, edge_at(self, place_at(self, x, y)))
	local by = y < 0 and 1 or y > self.h and -1 or 0
	if by ~= 0 and (by > 0 or self.up > 0) then
		self.dragging = self.options.ui_state:get_timer_queue():schedule_after(DRAG_MS, function()
			self.dragging = nil
			scroll(self, by)
			extend(self, x, y)
		end)
	end
end

-- Searching (ui.search) -----------------------------------------------------------------------------------------------------------

-- What there is of it in the rows from first to last, the lowest first.
local function hits_in(self, first, last)
	--: is(self, Part); is(first, Number); is(last, Number)
	--: returns(List(Hit))
	local wanted, found, index = search_folding.fold_for_search(self.finding or ""), {}, first
	--: is(found, List(Hit))
	if wanted == "" then return found end
	while index <= last do
		-- All rows of a line, as what is looked for can go on in the next one. begins: where each character is in the folded text
		local parts, begins, cells, size, line_last = {}, {}, {}, 0, 0
		--: is(parts, List(String)); is(begins, List(Number)); is(cells, List(Hit))
		while true do
			local row, own = row_at(self, index) or NO_ROW, index
			line_last = 0
			local function add(text, from, to)
				--: is(text, String); is(from, Number); is(to, Number)
				--: returns()
				local folded = search_folding.fold_for_search(text)
				if folded == "" then return end
				parts[#parts + 1], begins[#begins + 1], cells[#cells + 1] = folded, size + 1, { row = own, from = from, last_row = own, to = to }
				size = size + #folded
			end
			each(row, function(text, from, to)
				if from > line_last + 1 then add(" ", line_last + 1, from - 1) end
				line_last = to
				add(text, from, to)
			end)
			index = index + 1
			if not row.goes_on or index > last then break end
		end
		local text, at, on = table.concat(parts), 1, 1
		while true do
			local from, to = text:find(wanted, at, true)
			if not from or not to then break end
			while begins[on + 1] and (begins[on + 1] or 0) <= from do on = on + 1 end
			local begin, ended = cells[on], on
			while begins[ended + 1] and (begins[ended + 1] or 0) <= to do ended = ended + 1 end
			local finish = cells[ended]
			if begin and finish then found[#found + 1] = { row = begin.row, from = begin.from, last_row = finish.row, to = finish.to } end
			at = to + 1
		end
	end
	local turned = {}
	--: is(turned, List(Hit))
	for i = #found, 1, -1 do turned[#turned + 1] = found[i] or found[1] end
	return turned
end

local function bring(self, number)
	--: is(self, Part); is(number, Number)
	--: returns()
	local hit = self.hits[number]
	if not hit then return end
	self.at = number
	select(self, { row = hit.row, column = hit.from - 1 }, { row = hit.last_row, column = hit.to })
	local first = first_live(self) - self.up
	if hit.row < first or hit.row >= first + max(1, floor(self.h / self.drawn.cell_height)) then scroll_to(self, max(0, first_live(self) - hit.row + floor(self.room_rows / 3))) end
	self.changes:record_change("found")
end

-- In those rows that weren't looked through yet.
function look_for_more(self)
	--: is(self, Part)
	--: returns()
	local above = #self.above
	if above > self.sought then
		for _, hit in ipairs(hits_in(self, 1 - above, -self.sought)) do self.hits[#self.hits + 1] = hit end
		self.sought = above
		self.version = self.version + 1
	end
	local origin = self.origin
	if origin then
		for number, hit in ipairs(self.hits) do
			if hit.row <= origin then
				self.origin = nil
				bring(self, number)
				break
			end
		end
		-- All of it is below.
		if self.origin and self.is_all then
			self.origin = nil
			if self.hits[1] then bring(self, #self.hits) end
		end
	end
	self.changes:record_change("found")
	self.changes:record_change("")
end

local function find(self, text)
	--: is(self, Part); is(text, String)
	--: returns()
	self.hits, self.sought, self.version, self.at = {}, 0, self.version + 1, nil
	if text == "" then
		self.finding, self.origin, self.began, self.wanted_up = nil, nil, nil, self.up
		unselect(self)
		if self.up == 0 then
			-- As if somebody had scrolled down again.
			self.up = 1
			scroll_to(self, 0)
		end
		self.changes:record_change("found")
		return
	end
	-- While somebody types, each letter counts from where they were at the first.
	self.began = self.began or first_live(self) - self.up + self.room_rows - 1
	self.finding, self.origin = text, self.began
	unselect(self)
	local screen = self.shown
	if screen then self.hits = hits_in(self, 1, #screen.rows) end
	if not self.terminal.history then self.is_all = true end
	look_for_more(self)
	fetch(self)
end

-- The program goes on being seen. What was looked for is looked for again if somebody goes on with it.
local function stop_finding(self)
	--: is(self, Part)
	--: returns()
	local text = self.finding
	if not text then return end
	find(self, "")
	self.found_before = text
end

local function searched_of(self)
	--: is(self, Part)
	--: returns(searching.SearchableContent)
	return { set_search_text = function(text)
		self.found_before = nil
		find(self, text)
	end, move_by_matches = function(by)
		local before = self.found_before
		if before then
			self.found_before = nil
			return find(self, before)
		end
		self.origin = nil
		if #self.hits > 0 then bring(self, ((self.at or 1) - 1 - by) % #self.hits + 1) end
	end, get_state = function()
		self.changes:record_read("found")
		local at, count = self.at, #self.hits
		local hit = at and self.hits[at]
		local row = hit and row_at(self, hit.row)
		return { match_count = count, current_match_index = at and count - at + 1, is_complete = self.finding == nil or self.is_all, current_match_text = row and rows.text_from_runs(row.stretches) or "" }
	end }
end

-- The pointer ---------------------------------------------------------------------------------------------------------------------

local function link_at(self, place)
	--: is(self, Part); is(place, Place)
	--: returns(Optional(String))
	local column = column_at(self, place)
	for _, stretch in ipairs((row_at(self, place.row) or NO_ROW).stretches) do
		local count = stretch.is_one_character and 1 or #rows.characters(stretch)
		if column >= stretch.column and column < stretch.column + count * stretch.cells_per_character then return stretch.look.link end
	end
	return nil
end

local function tell_point(self, what, p)
	--: is(self, Part); is(what, terminals.PointKind); is(p, controls.PointerInput)
	--: returns()
	local point, screen = self.terminal.point, self.shown
	if not point or not screen then return end
	local place = place_at(self, p.x, p.y)
	local column, row = max(1, min(floor(place.column) + 1, screen.columns)), max(1, place.row)
	local drawn = self.drawn
	local own_x, own_y = max(0, min((p.x / drawn.cell_width + self.left) % 1, 1)), max(0, min(p.y / drawn.cell_height % 1, 1))
	if what == "move" then
		-- Programs count in cells.
		if self.last_row == row and self.last_column == column then return end
	end
	self.last_row, self.last_column = row, column
	local own = { discriminator = what, button = BUTTONS[p.button or ""], column = column, row = row, x = own_x, y = own_y, has_shift = p.is_shift_pressed, has_ctrl = p.is_ctrl_pressed, has_alt = false }
	--: is(own, terminals.Point)
	point(own, nothing)
end

local function wheel(self, p)
	--: is(self, Part); is(p, controls.PointerInput)
	--: returns(Boolean)
	local screen = self.shown
	if not screen then return false end
	if screen.takes_wheel and self.up == 0 and self.terminal.point and not screen.ending then
		self.wheel_y, self.wheel_x = self.wheel_y + p.scroll_dy, self.wheel_x + p.scroll_dx
		while abs(self.wheel_y) >= WHEEL do
			tell_point(self, self.wheel_y < 0 and "wheel_up" or "wheel_down", p)
			self.wheel_y = self.wheel_y + (self.wheel_y < 0 and WHEEL or -WHEEL)
		end
		while abs(self.wheel_x) >= WHEEL do
			tell_point(self, self.wheel_x < 0 and "wheel_left" or "wheel_right", p)
			self.wheel_x = self.wheel_x + (self.wheel_x < 0 and WHEEL or -WHEEL)
		end
		return true
	end
	if p.scroll_dy == 0 or p.scroll_dy > 0 and self.up == 0 or p.scroll_dy < 0 and not self.terminal.history and first_live(self) == 1 then return false end
	self.wheel_y = self.wheel_y + p.scroll_dy
	local by = self.wheel_y < 0 and ceil(self.wheel_y / self.drawn.cell_height) or floor(self.wheel_y / self.drawn.cell_height)
	if by == 0 then return true end
	self.wheel_y = self.wheel_y - by * self.drawn.cell_height
	return scroll(self, -by)
end

-- A finger scrolls, and is a press if it hasn't moved.
local function touch(self, p)
	--: is(self, Part); is(p, controls.PointerInput)
	--: returns(Boolean)
	if p.discriminator == "press" then
		self.finger_y, self.has_moved, self.wheel_y = p.y, false, 0
		return true
	end
	local from = self.finger_y
	if not from then return false end
	if p.discriminator == "move" then
		if abs(p.y - from) < 10 and not self.has_moved then return true end
		self.has_moved, self.finger_y = true, p.y
		p.scroll_dy, p.scroll_dx = from - p.y, 0
		wheel(self, p)
	elseif p.discriminator == "release" then
		self.finger_y = nil
		local screen = self.shown
		if not self.has_moved and screen and screen.takes_pointer and self.up == 0 then
			tell_point(self, "press", p)
			tell_point(self, "release", p)
		end
	else return false end
	return true
end

local function point(self, p)
	--: is(self, Part); is(p, controls.PointerInput)
	--: returns(Boolean)
	local screen = self.shown
	if not screen then return false end
	if p.discriminator == "wheel" then return wheel(self, p) end
	if p.device == "touch" then return touch(self, p) end
	local is_theirs = screen.takes_pointer and self.up == 0 and not p.is_shift_pressed and self.terminal.point ~= nil and not screen.ending
	if p.discriminator == "press" then
		ask_size(self)
		local place = place_at(self, p.x, p.y)
		if p.is_ctrl_pressed and p.button == "left" then
			local address = link_at(self, place)
			if address then
				local wanted = { discriminator = "wants to open", address = address }
				--: is(wanted, WantsToOpen)
				say(self, wanted)
				return true
			end
		end
		self.is_theirs = is_theirs
		if is_theirs then
			unselect(self)
			tell_point(self, "press", p)
			return true
		end
		if p.button ~= "left" then return false end
		local from, to = edge_at(self, place), nil
		--: is(to, Optional(Place))
		if p.press_count == 2 then from, to = word_at(self, place) elseif p.press_count > 2 then from, to = line_at(self, place) end
		local before = self.selection
		if p.is_shift_pressed and before and p.press_count == 1 then from, to = before.from, from end
		self.start = from
		if to then select(self, from, to) else unselect(self) end
		return true
	elseif p.discriminator == "release" then
		stop_drag(self)
		self.start = nil
		if self.is_theirs then tell_point(self, "release", p) end
		self.is_theirs = false
	elseif self.is_theirs or is_theirs and not self.start then tell_point(self, "move", p)
	elseif self.start then
		-- A press that shakes a little isn't a selection.
		local start, now = self.start, edge_at(self, place_at(self, p.x, p.y))
		if start and (self.selection or start.row ~= now.row or start.column ~= now.column) then extend(self, p.x, p.y) end
	end
	return true
end

-- Keys ----------------------------------------------------------------------------------------------------------------------------

local function keeps(e)
	--: is(e, controls.Key)
	--: returns(Boolean)
	if e.is_super_pressed or e.key_name == "menu" or e.key_name == "tab" and e.is_ctrl_pressed then return false end
	if e.key_name == "insert" and (e.is_ctrl_pressed or e.is_shift_pressed) then return false end
	return not (e.is_ctrl_pressed and e.is_shift_pressed and (e.key_name == "c" or e.key_name == "v"))
end

local function key_of(e)
	--: is(e, controls.Key)
	--: returns(Optional(terminals.Key))
	local name, text = terminals.TERMINAL_KEY_NAMES_BY_KEY_NAME[e.key_name or ""], e.text
	if name then return { discriminator = "named", name = name } end
	if e.key_name == "space" then return { discriminator = "character", text = " " } end
	if text and text ~= "" and not e.is_ctrl_pressed and not text:find("%c") then return { discriminator = "character", text = text } end
	local key = e.key_name
	if not key or not key:find("^[%z\1-\127\192-\255][\128-\191]*$") then return nil end
	return { discriminator = "character", text = e.is_shift_pressed and key:upper() or key }
end

local LOOKS = { page_up = 1, page_down = -1, home = math.huge, ["end"] = -math.huge }
--: is(LOOKS, Map(String, Number))

local function key(self, e)
	--: is(self, Part); is(e, controls.Key)
	--: returns(Boolean)
	local screen = self.shown
	if not screen or e.is_super_pressed or e.is_ctrl_pressed and e.key_name == "tab" then return false end
	local way = LOOKS[e.key_name or ""]
	if way and e.is_shift_pressed and not e.is_ctrl_pressed and not e.is_alt_pressed and not screen.is_whole_page then
		if way == -math.huge then scroll_to(self, 0) else scroll(self, way == math.huge and 1e6 or way * max(1, self.room_rows - 1)) end
		return true
	end
	if screen.ending or e.key_name == "f" and e.is_ctrl_pressed and not e.is_shift_pressed and not e.is_alt_pressed and not screen.is_whole_page then return false end
	local own = key_of(e)
	if not own then return false end
	ask_size(self)
	stop_finding(self)
	unselect(self)
	scroll_to(self, 0)
	-- What an input method or a key for several letters has made is no key that could be pressed.
	if own.discriminator == "character" and not own.text:find("^[%z\1-\127\192-\255][\128-\191]*$") then
		local typed = { text = own.text }
		--: is(typed, terminals.Typed)
		self.terminal.type_text(typed, sent(self))
	else
		local press = { key = own, has_shift = e.is_shift_pressed, has_ctrl = e.is_ctrl_pressed, has_alt = e.is_alt_pressed, has_super = false }
		--: is(press, terminals.Press)
		self.terminal.press(press, sent(self))
	end
	return true
end

local function paste(self, text)
	--: is(self, Part); is(text, String)
	--: returns()
	local screen = self.shown
	if not screen or screen.ending then return end
	stop_finding(self)
	unselect(self)
	scroll_to(self, 0)
	local function hand_over(may_run_lines)
		--: is(may_run_lines, Boolean)
		--: returns()
		local pasted = { text = text, may_run_lines = may_run_lines }
		--: is(pasted, terminals.Paste)
		self.terminal.paste(pasted, sent(self))
	end
	if screen.knows_pasting or not text:find("[\r\n]") then return hand_over(false) end
	local lines = { discriminator = "would run lines", text = text, paste_anyway = function() hand_over(true) end }
	--: is(lines, WouldRunLines)
	say(self, lines)
end

local function layer()
	--: returns(Layer)
	local made = { boxes = {}, draw = function() end }
	--: is(made, Layer)
	made.draw = function(list)
		for _, box in ipairs(made.boxes) do list:shape({ x = box.x, y = box.y, width = box.w, height = box.h }, { discriminator = "image", image = box.image, x = box.own_x, y = box.own_y, width = box.own_w, height = box.own_h }) end
	end
	return made
end

-- Its element ---------------------------------------------------------------------------------------------------------------------

function M.new(terminal, options)
	--: is(terminal, Terminal)
	--: is(options, Options)
	--: returns(Part)
	local self = setmetatable({ asks = false, terminal = terminal, options = options, drawn = drawing.new(options.style, options.colors), scroll_bar_state = bars.new(), changes = changes.create_change_log(), latest = nil, shown = nil, above = {}, more = nil, is_all = false,
		fetching = nil, up = 0, wanted_up = 0, turn = 0, finding = nil, found_before = nil, hits = {}, sought = 0, version = 0, at = nil, origin = nil, began = nil, searchable_content = nil, first = 1, left = 0, w = 0, h = 0, room_rows = 24, under = 1, grows = false, is_used = false, sizing = nil, dragging = nil, selection = nil, start = nil, is_theirs = false, finger_y = nil, has_moved = false,
		wheel_x = 0, wheel_y = 0, last_row = 0, last_column = 0, seen = {}, draws = {}, images = weak_map(), last_image = 0, below = layer(), over = layer(), trouble = nil, is = nil, make = nil, following = nil, arrange = nil }, Part)
	--: is(self.latest, Optional(Screen)); is(self.shown, Optional(Screen)); is(self.above, List(Row)); is(self.more, Optional(Function({ results.ResultCallback(results.ListPage(terminals.Line)) }, { results.Operation })))
	--: is(self.fetching, Optional(results.Operation)); is(self.sizing, Optional(timers.Timer)); is(self.dragging, Optional(timers.Timer)); is(self.selection, Optional(Selection)); is(self.start, Optional(Place)); is(self.finger_y, Optional(Number))
	--: is(self.seen, List(Seen)); is(self.draws, List(elements.DrawFunction)); is(self.images, Map(terminals.PictureData, Known)); is(self.trouble, Optional(String)); is(self.is, Optional(controls.ControlProperties))
	--: is(self.make, Optional(Function({ String }, { elements.Element }))); is(self.following, Optional(results.Operation)); is(self.arrange, Optional(elements.LayoutManager))
	--: is(self.finding, Optional(String)); is(self.found_before, Optional(String)); is(self.hits, List(Hit)); is(self.at, Optional(Number)); is(self.origin, Optional(Number)); is(self.began, Optional(Number)); is(self.searchable_content, Optional(searching.SearchableContent))
	self.searchable_content = searched_of(self)
	self.following = terminal.follow({
		on_started = function()
			self.trouble = nil
			self.changes:record_change("state")
		end,
		on_interrupted = function(why)
			self.trouble = why
			self.changes:record_change("state")
		end,
		on_event = function(happening)
			if happening.discriminator ~= "seen" then return options.on_event(happening) end
			local before, screen = self.latest, happening.screen
			self.latest = screen
			-- What somebody looks at above stands still.
			if not is_still(self) then show(self, screen) end
			self.changes:record_change("state")
			local ending, waits_for = screen.ending, screen.waits_for
			if waits_for and (not before or before.waits_for ~= waits_for) then options.on_event({ discriminator = "waits", waits_for = waits_for }) end
			if ending and not (before and before.ending) then options.on_event({ discriminator = "ended", exit_result = ending }) end
			if not before then ask_size(self) end
		end,
	})
	return self
end

function Part:ask() self.asks = true end

function Part:close()
	local following, fetching, sizing = self.following, self.fetching, self.sizing
	if following then following.cancel() end
	if fetching then fetching.cancel() end
	if sizing then self.options.ui_state:get_timer_queue():cancel_timer(sizing) end
	stop_drag(self)
	self.following, self.fetching, self.sizing = nil, nil, nil
end

function Part:state()
	--: returns(State)
	self.changes:record_read("state")
	local screen = self.latest
	return { title = screen and screen.title or "", directory = screen and screen.directory or "", waits_for = screen and screen.waits_for, progress = screen and screen.progress, ending = screen and screen.ending, trouble = self.trouble }
end

local function draw_back(list, w, h, args) list:fill(0, 0, w, h, args[1] or 0) end
--: is(draw_back, elements.DrawFunction)

-- Always the same function for the same row of the room, as one that is another is drawn anew.
local function draw_of(self, number)
	--: is(self, Part); is(number, Number)
	--: returns(elements.DrawFunction)
	local known = self.draws[number]
	if known then return known end
	local function draw(list, _, _, _, status)
		--: is(list, display.DisplayList); is(status, elements.DrawingStatus)
		local seen = self.seen[number]
		local row = seen and seen.row
		if not seen or not row then return end
		seen.shown.is_used = status.is_focused
		self.drawn:row(list, row, seen.shown)
	end
	--: is(draw, elements.DrawFunction)
	self.draws[number] = draw
	return draw
end

local function image_of(self, data)
	--: is(self, Part); is(data, terminals.PictureData)
	--: returns(Optional(Known))
	local known, picture = self.images[data], self.options.picture
	if known or not picture then return known end
	local image = picture(data)
	if not image then return nil end
	self.last_image = self.last_image + 1
	known = { image = image, number = self.last_image }
	--: is(known, Known)
	self.images[data] = known
	return known
end

-- The pictures over the text, or under it, as one drawing for each.
local function add_pictures(self, children, is_below)
	--: is(self, Part); is(children, List(elements.Element)); is(is_below, Boolean)
	--: returns()
	local drawn, own, args = self.drawn, is_below and self.below or self.over, {}
	--: is(args, List(Number))
	own.boxes = {}
	for number = 1, self.room_rows do
		local row = row_at(self, self.first + number - 1)
		for _, one in ipairs(row and row.pictures or {}) do
			local image = one.is_below_text == is_below and one.part.width > 0 and one.part.height > 0 and image_of(self, one.data) or nil
			if image then
				local x, y, w, h = (one.column - 1 - self.left) * drawn.cell_width + one.shift_x_pixels, (number - 1) * drawn.cell_height + one.shift_y_pixels, one.columns * drawn.cell_width, one.rows * drawn.cell_height
				local by_x, by_y = w / one.part.width, h / one.part.height
				local box = { x = x, y = y, w = w, h = h, own_x = x - one.part.x * by_x, own_y = y - one.part.y * by_y, own_w = image.image.width * by_x, own_h = image.image.height * by_y, image = image.image }
				--: is(box, Image)
				own.boxes[#own.boxes + 1] = box
				for _, value in ipairs({ image.number, x, y, w, h, box.own_x, box.own_y }) do args[#args + 1] = value end
			end
		end
	end
	if #own.boxes > 0 then children[#children + 1] = { discriminator = "drawing", width = 0, height = 0, draw_arguments = args, draw = own.draw } end
end

-- The first and the last child fill it, and so do pictures; rows stand below each other.
local function arranged(self)
	--: is(self, Part)
	--: returns(elements.LayoutManager)
	return {
		measure_intrinsic_widths = function()
			local screen = self.latest
			return 2 * self.drawn.cell_width, (screen and screen.columns or 80) * self.drawn.cell_width
		end,
		place_children = function(children, room)
			--: is(children, elements.LayoutChildren); is(room, elements.AvailableSpace)
			local screen, high = self.latest, self.drawn.cell_height
			local own = (screen and #screen.rows or 24) * high
			local h = self.grows and min(own, room.height or own) or room.height or own
			has_room(self, room.width, h)
			local number = 0
			for i = 1, children.count do
				local child = children.get_child(i)
				local is_row = i > self.under and i <= self.under + self.room_rows
				child:measure(room.width, is_row and high or h)
				child:set_position(0, is_row and number * high or 0)
				if is_row then number = number + 1 end
			end
			return room.width, h
		end,
	}
end

local function is_same_cursor(a, b)
	--: is(a, Optional(terminals.Cursor)); is(b, Optional(terminals.Cursor))
	--: returns(Boolean)
	if not a or not b then return a == b end
	return a.column == b.column and a.shape == b.shape
end

local function is_of(self)
	--: is(self, Part)
	--: returns(controls.ControlProperties)
	return { role = "terminal", name = self.terminal.name, is_focusable = true, is_focus_requested = self.asks, cursor_shape = "text", should_capture_key = function(e)
		-- Once the program has ended, nobody is there to take a key, so the keys are those of whatever shows this.
		local latest = self.latest
		return not (latest and latest.ending) and keeps(e)
	end, on_key = function(e) return key(self, e) end, on_pointer_input = function(p) return point(self, p) end,
		get_copied_text = function() return self:selected_text() end, paste_text = function(text) paste(self, text) end,
		on_focus_change = function(change)
			local got = change.is_focused
			self.is_used = got
			if got then self.asks = false end
			local tell = self.terminal.tell_focus
			local focus = { is_in_front = got }
			--: is(focus, terminals.Focus)
			if tell then tell(focus, nothing) end
			if got then ask_size(self) end
		end }
end

local function make(self)
	--: is(self, Part)
	--: returns(elements.Element)
	self.changes:record_read("")
	self.scroll_bar_state.changes:record_read("wanted")
	local screen, drawn, wanted = self.shown, self.drawn, self.scroll_bar_state.requested_visible_start
	if wanted then
		self.scroll_bar_state.requested_visible_start = nil
		local all = #self.above + (screen and #screen.rows or 0)
		scroll_to(self, #self.above + first_live(self) - 1 - floor(wanted * all + 0.5))
		screen = self.shown
	end
	self.first = first_live(self) - self.up
	local cursor = screen and not is_still(self) and not screen.ending and screen.cursor or nil
	local fits = floor(self.w / drawn.cell_width + 0.001)
	-- With less room than others who look at it have, one sees where the cursor is.
	self.left = cursor and self.w > 0 and max(0, min(cursor.column - fits, (screen and screen.columns or 0) - fits)) or 0
	local colors = screen and screen.colors or AS_THEY_ARE
	local children = {}
	--: is(children, List(elements.Element))
	children[1] = { discriminator = "drawing", width = 0, height = 0, draw = draw_back, draw_arguments = { drawing.get_background_color(self.options.colors, colors) } }
	add_pictures(self, children, true)
	self.under = #children
	local spans, last_index = {}, self.first + self.room_rows - 1
	--: is(spans, Map(Number, List(drawing.Span)))
	for _, hit in ipairs(self.hits) do
		-- The lowest are the first.
		if hit.last_row < self.first then break end
		for index = max(hit.row, self.first), min(hit.last_row, last_index) do
			local own = spans[index] or {}
			own[#own + 1] = { from = index == hit.row and hit.from or 1, to = index == hit.last_row and hit.to or screen and screen.columns or 1 }
			spans[index] = own
		end
	end
	local selection, from, to = self.selection, nil, nil
	--: is(from, Optional(Place)); is(to, Optional(Place))
	if selection then from, to = in_order(selection) end
	for number = 1, self.room_rows do
		local index = self.first + number - 1
		local row, columns = row_at(self, index), screen and screen.columns or 0
		local first, last = 1, 0
		if from and to and index >= from.row and index <= to.row then
			first = index == from.row and from.column + 1 or 1
			last = index == to.row and to.column or columns
		end
		local own = cursor and cursor.row == index and cursor or nil
		local seen = self.seen[number]
		if not seen or seen.version ~= self.version or seen.row ~= row or seen.shown.changed ~= colors or seen.shown.from ~= first or seen.shown.to ~= last or not is_same_cursor(seen.shown.cursor, own) then
			seen = { row = row, shown = { found = spans[index] or NONE, columns = columns, changed = colors, from = first, to = last, cursor = own, is_used = false }, stamp = (seen and seen.stamp or 0) + 1, version = self.version }
			--: is(seen, Seen)
			self.seen[number] = seen
		end
		children[#children + 1] = { discriminator = "drawing", width = 0, height = drawn.cell_height, draw = draw_of(self, number), draw_arguments = { seen.stamp, self.left } }
	end
	add_pictures(self, children, false)
	local is, arrange = self.is or is_of(self), self.arrange or arranged(self)
	self.is, self.arrange = is, arrange
	-- Only the row with the cursor is told to who can't see it.
	local at = cursor and row_at(self, cursor.row)
	is.value_text = at and rows.text_from_runs(at.stretches) or ""
	-- What is drawn right in a group isn't cut off by it.
	return { discriminator = "group", key = "screen", control = is, layout_manager = WHOLE, clip_border = { border_width_px = 0, corner_radius_px = 0 }, children = { { discriminator = "group", key = "rows", layout_manager = arrange, children = children } } }
end

function Part:create_element(own_key, grows)
	--: is(own_key, String)
	--: is(grows, Optional(Boolean))
	--: returns(elements.Element)
	self.grows = grows or false
	local own = self.make or function() return make(self) end
	self.make = own
	return elements.create_part(own_key, own)
end

-- What turns the pictures of a terminal into pixels. decode_png(data) -> a surface, or nil and why (draw.png_decoder); what it gives is as large as the file says, up to its own limit.
function M.pixels(memory, decode_png)
	--: is(memory, memories.Memory)
	--: is(decode_png, Function({ String }, { Optional(pixel_images.PixelImage), Optional(String) }))
	--: returns(Function({ terminals.PictureData }, { Optional(pixel_images.PixelImage) }))
	return function(data)
		--: is(data, terminals.PictureData)
		if data.kind == "png" then return (decode_png(data.bytes)) end
		local bytes, step, count = data.bytes, data.kind == "rgba" and 4 or 3, data.width * data.height
		if #bytes < count * step then return nil end
		local px = memory.UInt32s(count)
		for i = 0, count - 1 do
			local red, green, blue, solid = bytes:byte(i * step + 1, i * step + 4)
			if step == 3 then solid = 255 end
			if red and green and blue and solid then
				local by = solid / 255
				px:set(i, solid * 16777216 + floor(red * by + 0.5) * 65536 + floor(green * by + 0.5) * 256 + floor(blue * by + 0.5))
			end
		end
		return { pixels = px, width = data.width, height = data.height }
	end
end

return M
