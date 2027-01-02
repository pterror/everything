-- The lines of a table, in groups (`tbody`). Those near what is seen get their lines at once, the others while the browser has nothing else to do, so that all of the table is there to find, print and read aloud. `content-visibility` has the
-- browser lay out only the groups that are near. Beyond MOST_LINES the others hold only their names, which the browser's own search finds. So 100,000 songs are 1,000 groups and some hundred lines. A line that isn't here yet
-- (ui.control's Source) is asked for by the group that it's in, which shows its lines once it has all of them.
--
--   rows.new({ browser, matcher, when_idle, table, port, el, make, soon, shown }) -> Rows. shown(): called after lines were put there or changed. make(id, index, is_unseen): the elements of a line. soon(): has refresh() called, as something in a line is different. when_idle(work): once the browser has time
--     rows.table: its element. rows:across(): how many lines are side by side. rows:seen(): how many are in sight, without the last. rows:node(id)
--     rows:update(el): the table is another one, or what it shows. rows:forget_heights(): the lines look different, so the groups that have none now would be of another height
--     rows:refresh(active): something in the lines that are there may be different. active: the line that holds its place if one of them grows
--     rows:place(active) -> what holds its place when lines change: that line if it is seen, or else the first that starts on the screen. rows:go(place): puts that line where it was on the screen, or the one that took its place in the list
--     rows:reveal(id, first): has that line in sight, and gives it: at the nearer edge, or at the lower one if it was further down before. nil if it isn't known yet where it is, or it isn't here. first: index of the first line on the screen before a change
--     rows:mark(node): Tab gets to that line, or to the whole table if it's nil
--     rows:close(): the table is gone
local browsers = require("web.browser")
local changes = require("object_store.change_tracking")
local looks = require("ui.style_sheets")
local markup = require("ui.markup")
local matching = require("browser_client.dom_update")
local ports = require("browser_client.viewport")
local things = require("ui.page_description")

local M = {}

--: local HTMLElement = browsers.HTMLElement
--: local Table = things.TableElement
--: local Wanted = markup.Element
-- index: of the line in the table, from 1. is_unseen: made without what costs something to get (ui.page_description' Table).
--: Line = { id = String, index = Number, is_unseen = Boolean, made = Function({ String, Boolean }, { List(things.TableCell) }), look = Optional(looks.StyleRule), reader = changes.ChangeReader, wanted = Wanted }
-- top: of the line below the header (CSS pixels). first: index of the first line that is whole on the screen.
--: Place = { id = String, index = Number, top = Number, first = Number }
-- height: when it was near the last time; nil if it never was. stands: the size that the browser has instead of laying it out, "" for none. reader: of which lines are in it.
--: Group = { node = HTMLElement, lines = Optional(List(Line)), is_near = Boolean, names = String, height = Optional(Number), stands = Optional(String), reader = changes.ChangeReader }
--: Ids = { all = List(String), is_here = Boolean }
--: Options = { browser = browsers.Window, matcher = matching.Matcher, when_idle = Function({ Function({}, {}) }, {}), table = HTMLElement, port = ports.Port, el = Table, make = Function({ String, Number, Boolean }, { Wanted }), soon = Function({}, {}), shown = Function({}, {}) }
--: is_data_type(Options)

-- About as many lines in a group.
local SIZE = 100
-- Larger tables don't have all of their lines in the page. 30,000 files take 0.5 s to make and 130 MB more than those near what is seen.
local MOST_LINES = 30000
-- How long groups that nobody sees are filled before the browser gets its turn.
local SLICE_MS = 4

local floor, max, min = math.floor, math.max, math.min

local Rows = {}
Rows.__index = Rows

local function group_at(self, index)
	--: is(self, Rows); is(index, Number)
	--: returns(Optional(Group))
	return self.groups[floor((index - 1) / self.size) + 1]
end

local function add(self, node)
	--: is(self, Rows); is(node, HTMLElement)
	--: returns(HTMLElement)
	local group = { node = node, lines = nil, is_near = false, names = "", height = nil, stands = nil, reader = changes.create_change_reader(self.soon) } --: is(group, Group)
	self.groups[#self.groups + 1] = group
	self.sight.observe(node)
	return node
end

local function forget(self, group)
	--: is(self, Rows); is(group, Group)
	--: returns()
	for _, line in ipairs(group.lines or {}) do
		-- It may stand in another group by now.
		if self.lines[line.id] == line then
			changes.stop_tracking_reads(line.reader)
			self.lines[line.id] = nil
		end
	end
	group.lines = nil
end

-- Whether all lines are in the page, also those that nobody sees.
local function has_all(self)
	--: is(self, Rows)
	--: returns(Boolean)
	local source = self.el.item_source
	return not source.is_partially_loaded and source.count_items() <= MOST_LINES
end

-- Has the browser lay it out only while it's near. count: of its lines.
local function stand(self, group, count)
	--: is(self, Rows); is(group, Group); is(count, Number)
	--: returns()
	local size = group.is_near and "" or (group.height or count * self.each) .. "px"
	-- The browser writes it in a way of its own, so it's compared with what was set.
	if group.stands == size then return end
	group.stands = size
	local style = group.node.style
	style.contentVisibility = size == "" and "" or "auto"
	style.containIntrinsicBlockSize = size
end

local function same_lines(before, lines)
	--: is(before, Optional(List(Line))); is(lines, List(Line))
	--: returns(Boolean)
	if not before or #before ~= #lines then return false end
	for i, line in ipairs(lines) do
		local other = before[i]
		if not other or other.id ~= line.id then return false end
	end
	return true
end

-- at: which group it is, from 1.
local function show(self, group, at)
	--: is(self, Rows); is(group, Group); is(at, Number)
	--: returns()
	local node, from, el = group.node, (at - 1) * self.size + 1, self.el
	local source = el.item_source
	local ids, wrong = changes.track_reads(group.reader, function()
		local to = min(from + self.size - 1, source.count_items())
		local all = {} --: is(all, List(String))
		for index = from, to do
			local id = source.find_key_at(index)
			if id then all[#all + 1] = id end
		end
		local found = { all = all, is_here = #all == max(0, to - from + 1) } --: is(found, Ids)
		return found
	end)
	--: is(ids, Optional(Ids))
	if not ids then error(wrong or "", 0) end
	-- Until all are here, those that were there stay.
	if not ids.is_here then return end
	if not group.lines then
		if group.names ~= "" then
			group.names = ""
			node.textContent = ""
		end
		node.hidden = false
		node.style.blockSize, node.style.lineHeight, node.style.whiteSpace = "", "", ""
	end
	local lines, is_in = {}, {} --: is(lines, List(Line)); is(is_in, Set(String))
	for i, id in ipairs(ids.all) do
		local index, line = from + i - 1, self.lines[id]
		if not line or line.reader.is_invalidated or line.is_unseen and group.is_near or line.index ~= index or line.made ~= el.create_row_cells or line.look ~= el.row_style_rule then
			local reader, is_unseen = line and line.reader or changes.create_change_reader(self.soon), not group.is_near
			local wanted, why = changes.track_reads(reader, function() return self.make(id, index, is_unseen) end)
			if not wanted then error(why or "", 0) end
			local new = { id = id, index = index, is_unseen = is_unseen, made = el.create_row_cells, look = el.row_style_rule, reader = reader, wanted = wanted } --: is(new, Line)
			line = new
			self.lines[id] = new
		end
		lines[#lines + 1] = line
		is_in[id] = true
	end
	local before = group.lines
	group.lines = lines
	if before and same_lines(before, lines) then
		local is_other = false
		for i, line in ipairs(lines) do
			local one = node.children.item(i - 1)
			if one and line ~= before[i] then
				self.matcher.match(one, line.wanted)
				is_other = true
			end
		end
		if is_other then self.shown() end
		return
	end
	local pieces = {} --: is(pieces, List(markup.HtmlNode))
	for i, line in ipairs(lines) do pieces[i] = line.wanted end
	self.matcher.match_all(node, pieces, nil)
	self.shown()
	for _, line in ipairs(before or {}) do
		if self.lines[line.id] == line and not is_in[line.id] then
			local index, is_there = source.find_index_of(line.id)
			if not (is_there and index == line.index) then
				changes.stop_tracking_reads(line.reader)
				self.lines[line.id] = nil
			end
		end
	end
end

local function show_near(self)
	--: is(self, Rows)
	--: returns()
	for at, group in ipairs(self.groups) do if group.is_near then show(self, group, at) end end
end

-- height: what it is guessed to be.
local function empty(self, group, height)
	--: is(self, Rows); is(group, Group); is(height, Number)
	--: returns()
	local node = group.node
	local style = node.style
	if not group.is_near then changes.stop_tracking_reads(group.reader) end
	if group.lines then
		group.stands = nil
		style.contentVisibility, style.containIntrinsicBlockSize = "", ""
		forget(self, group)
		node.replaceChildren()
	end
	local high = group.height or height
	local size = high .. "px"
	if style.blockSize == size then return end
	style.blockSize = size
	-- Each name stands where its line would be, for a browser that scrolls to one that it has found.
	style.lineHeight = high / self.size .. "px"
	style.whiteSpace = "pre"
end

-- Groups that aren't near are as high as when they were, or as their lines would be: by the geometric mean of those that are near, as in ui.item_height_estimates, since a single line can be a hundred times as high as the others.
local function measure(self)
	--: is(self, Rows)
	--: returns()
	local logs, height, measured = 0, 0, 0
	for _, group in ipairs(self.groups) do
		if group.lines and group.is_near then
			height = height + group.node.offsetHeight
			local children = group.node.children
			for i = 0, children.length - 1 do
				local line = children.item(i)
				local high = line and line.getBoundingClientRect().height or 0
				if high > 0 then logs, measured = logs + math.log(high), measured + 1 end
			end
		end
	end
	-- Tiles beside each other share their height, and all are equally high.
	if measured > 0 then self.each = self.wide > 1 and height / measured or math.exp(logs / measured) end
	local all, total = has_all(self), self.el.item_source.count_items()
	for at, group in ipairs(self.groups) do
		local count = max(0, min(self.size, total - (at - 1) * self.size))
		if group.lines and (group.is_near or all) then stand(self, group, count) else empty(self, group, count * self.each) end
	end
end

-- Fills the next groups that aren't near, as long as a slice lasts.
local function fill_some(self)
	--: is(self, Rows)
	--: returns()
	local now_ms = self.browser.performance
	local ends = now_ms.now() + SLICE_MS
	local source, all = self.el.item_source, has_all(self)
	while true do
		local at = self.later
		local group = at and self.groups[at]
		if not at or not group or self.is_closed then
			self.later = nil
			return
		elseif now_ms.now() >= ends then return self.when_idle(function() fill_some(self) end) end
		self.later = at + 1
		if group.is_near then continue end
		if all then
			stand(self, group, min(self.size, source.count_items() - (at - 1) * self.size))
			show(self, group, at)
		elseif not group.lines then
			local names = {} --: is(names, List(String))
			for index = (at - 1) * self.size + 1, at * self.size do
				local id = source.find_key_at(index)
				if id then names[#names + 1] = source.get_name(id) end
			end
			local text = table.concat(names, "\n")
			if group.names ~= text then
				group.names = text
				group.node.textContent = text
			end
			group.node.setAttribute("hidden", "until-found")
		end
	end
end

-- Brings the groups that aren't near up to date, a few at a time: with their lines, or only the names of these.
local function fill_later(self)
	--: is(self, Rows)
	--: returns()
	if self.el.item_source.is_partially_loaded then return end
	local is_going_on = self.later ~= nil
	self.later = 1
	if not is_going_on then self.when_idle(function() fill_some(self) end) end
end

local function fill(self)
	--: is(self, Rows)
	--: returns()
	show_near(self)
	measure(self)
	fill_later(self)
end

function M.new(o)
	--: is(o, Options)
	--: returns(Rows)
	local node, browser = o.table, o.browser
	local groups, lines = {}, {} --: is(groups, List(Group)); is(lines, Map(String, Line))
	local seen = function(_) end --: is(seen, Function({ List(browsers.IntersectionObserverEntry) }, {}))
	-- Two screens before and after.
	local sight = browser.IntersectionObserver.new(function(entries) seen(entries) end, { rootMargin = "200% 0px", scrollMargin = "200% 0px" })
	-- each: CSS pixels for each line, as measured last (the geometric mean). Until then a guess, as groups without any height would all be in sight, and all be asked for.
	-- later: the next of those that aren't near to be brought up to date; nil if all are. held: where to go, while it isn't known yet where that is, or its lines aren't here. stood: the line that it stood at last.
	local self = setmetatable({ browser = browser, matcher = o.matcher, when_idle = o.when_idle, table = node, port = o.port, el = o.el, make = o.make, soon = o.soon, shown = o.shown, groups = groups, lines = lines, sight = sight, size = SIZE, wide = 1, each = 30, width = 0,
		later = nil, marked = nil, held = nil, stood = nil, going = changes.create_change_reader(o.soon), watcher = nil, is_closed = false }, Rows)
	--: is(self.later, Optional(Number)); is(self.marked, Optional(HTMLElement)); is(self.held, Optional(Place)); is(self.stood, Optional(String)); is(self.watcher, Optional(browsers.ResizeObserver))
	seen = function(entries)
		for _, entry in ipairs(entries) do
			for _, group in ipairs(self.groups) do
				if group.node == entry.target then
					if group.is_near and not entry.isIntersecting and group.lines then group.height = entry.boundingClientRect.height end
					group.is_near = entry.isIntersecting
					break
				end
			end
		end
		fill(self)
		-- The active one may have come with them.
		self.soon()
	end
	local there = node.querySelectorAll("tbody")
	for i = 0, there.length - 1 do
		local one = browser.HTMLElement.of(there.item(i))
		if one then add(self, one) end
	end
	-- Whoever scrolls by hand doesn't want to go anywhere else any more.
	local function let_go() self.held, self.stood = nil, nil end
	node.listen.wheel(let_go, { passive = true })
	node.listen.touchmove(let_go, { passive = true })
	local watcher = browser.ResizeObserver.new(function()
		if node.clientWidth == self.width then return end
		self.width = node.clientWidth
		self:forget_heights()
		self:update(self.el)
	end)
	self.watcher = watcher
	watcher.observe(node)
	return self
end

function Rows:across() return self.wide end

function Rows:seen()
	--: returns(Number)
	local top, bottom, count = self.port.below_header(), self.port.bottom(), 0
	for _, group in ipairs(self.groups) do
		if group.lines and group.is_near and group.node.getBoundingClientRect().bottom > top then
			local children = group.node.children
			for i = 0, children.length - 1 do
				local line = children.item(i)
				local box = line and line.getBoundingClientRect()
				-- Browsers put what is scrolled on whole pixels.
				if box and box.bottom > top + 1 and box.top < bottom - 1 then count = count + 1 end
			end
		end
	end
	return max(1, count - 1)
end

function Rows:node(id)
	--: is(id, String)
	--: returns(Optional(HTMLElement))
	local line = self.lines[id]
	local group = line and group_at(self, line.index)
	return line and group and self.browser.HTMLElement.of(group.node.children.item((line.index - 1) % self.size)) or nil
end

function Rows:forget_heights()
	for _, group in ipairs(self.groups) do group.height = nil end
end

function Rows:refresh(active)
	--: is(active, Optional(String))
	--: returns()
	local is_other = self.going.is_invalidated
	for _, group in ipairs(self.groups) do is_other = is_other or group.is_near and group.reader.is_invalidated end
	for _, line in pairs(self.lines) do is_other = is_other or line.reader.is_invalidated end
	if not is_other then return end
	local place, style = self:place(active), self.port.node().style
	-- Otherwise the browser holds on to something, too.
	style.overflowAnchor = "none"
	show_near(self)
	measure(self)
	self:go(place)
	style.overflowAnchor = ""
	fill_later(self)
end

function Rows:update(el)
	--: is(el, Table)
	--: returns()
	self.el = el
	local document, first = self.browser.document, self.groups[1]
	if not first then
		local one = document.createElement("tbody")
		self.table.append(one)
		add(self, one)
		first = self.groups[1]
	end
	if not first then return end
	local style, across = self.browser.getComputedStyle(first.node), 0
	local columns = style.gridTemplateColumns --: is(columns, String)
	for _ in columns:gmatch("[^ ]+") do across = across + 1 end
	self.wide = max(1, across)
	-- Whole lines of tiles in each group.
	self.size = self.wide * max(1, floor(SIZE / self.wide + 0.5))
	local count = max(1, math.ceil(el.item_source.count_items() / self.size))
	while #self.groups < count do
		local one = document.createElement("tbody")
		self.table.append(one)
		add(self, one)
	end
	while #self.groups > count do
		local group = table.remove(self.groups)
		if group then
			self.sight.unobserve(group.node)
			changes.stop_tracking_reads(group.reader)
			forget(self, group)
			group.node.remove()
		end
	end
	local gap = style.rowGap == "normal" and "" or style.rowGap
	for i, group in ipairs(self.groups) do group.node.style.marginBlockStart = i == 1 and "" or gap end
	-- Before anybody has looked, the beginning is what is seen.
	if next(self.lines) == nil then first.is_near = true end
	fill(self)
end

-- first: index of the first line that is whole on the screen, if that is known.
local function place_of(self, id, first)
	--: is(self, Rows); is(id, String); is(first, Optional(Number))
	--: returns(Optional(Place))
	local line = self.lines[id]
	local group = line and group_at(self, line.index)
	-- The browser hasn't laid out the others.
	local node = group and group.is_near and self:node(id) or nil
	if not line or not node then return nil end
	local box, top = node.getBoundingClientRect(), self.port.below_header()
	if box.top <= top - 1 or box.bottom >= self.port.bottom() + 1 then return nil end
	return { id = id, index = line.index, top = box.top - top, first = first or line.index }
end

local function first_place(self)
	--: is(self, Rows)
	--: returns(Optional(Place))
	local top = self.port.below_header()
	for _, group in ipairs(self.groups) do
		if group.is_near and group.node.getBoundingClientRect().bottom >= top then
			for _, line in ipairs(group.lines or {}) do
				local place = place_of(self, line.id, nil)
				if place then return place end
			end
		end
	end
	return nil
end

function Rows:place(active)
	--: is(active, Optional(String))
	--: returns(Optional(Place))
	if self.held then return self.held end
	local begins = first_place(self)
	local index, stood = begins and begins.index, self.stood
	local place, before = begins, stood and place_of(self, stood, index) or nil
	-- Of several side by side, the one it already held on to, so that a look that shows fewer of them stands there again.
	if begins and before and math.abs(before.top - begins.top) < 1 then place = before end
	local found = active and place_of(self, active, index) or place
	self.stood = found and found.id
	return found
end

-- Without its lines, what is seen there is asked for, and they are as high as there is room for them.
local function come_near(self, group)
	--: is(self, Rows); is(group, Group)
	--: returns(Boolean)
	if not group.is_near then
		group.is_near = true
		fill(self)
	end
	if group.lines then return true end
	local box = group.node.getBoundingClientRect()
	if box.bottom < self.port.below_header() or box.top > self.port.bottom() then group.node.scrollIntoView({}) end
	return false
end

function Rows:go(place)
	--: is(place, Optional(Place))
	--: returns()
	self.held, self.stood = nil, place and place.id
	changes.stop_tracking_reads(self.going)
	if not place then return end
	local source = self.el.item_source
	local index = changes.track_reads(self.going, function()
		local at = source.find_index_of(place.id)
		return at and max(1, min(at, source.count_items())) or 0
	end) --: is(index, Optional(Number))
	-- It is told when that is known.
	if not index or index == 0 then
		self.held = place
		return
	end
	local group = group_at(self, index)
	if not group then return end
	-- Its lines come to where they were as soon as they are here.
	if not come_near(self, group) then
		self.held = place
		return
	end
	local id = source.find_key_at(index)
	local node = id and self:node(id)
	local by = node and node.getBoundingClientRect().top - self.port.below_header() - place.top or 0
	-- Parts of pixels would add up.
	if math.abs(by) >= 1 then self.port.by(by) end
end

function Rows:reveal(id, first)
	--: is(id, String); is(first, Optional(Number))
	--: returns(Optional(HTMLElement))
	local index, is_there = self.el.item_source.find_index_of(id)
	local group = index and group_at(self, index)
	if not index or not is_there or not group then return nil end
	self.held = nil
	if not come_near(self, group) then return nil end
	local node = self:node(id)
	self:mark(node)
	if node then
		local is_above = node.getBoundingClientRect().bottom <= self.port.below_header()
		node.scrollIntoView({ block = first and index > first and is_above and "end" or "nearest" })
	end
	return node
end

function Rows:mark(node)
	--: is(node, Optional(HTMLElement))
	--: returns()
	local before = self.marked
	if before and before ~= node then
		before.tabIndex = -1
		before.style.scrollMarginBlockStart = ""
	end
	if node then
		node.tabIndex = 0
		-- A browser that brings it into view leaves room for the header.
		node.style.scrollMarginBlockStart = self.port.below_header() - self.port.top() .. "px"
	end
	self.table.tabIndex = node and -1 or 0
	self.marked = node
end

function Rows:close()
	self.is_closed = true
	self.sight.disconnect()
	local watcher = self.watcher
	if watcher then watcher.disconnect() end
	changes.stop_tracking_reads(self.going)
	for _, group in ipairs(self.groups) do
		changes.stop_tracking_reads(group.reader)
		forget(self, group)
	end
end

M.Rows = Rows

return M
