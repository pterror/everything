-- The positions, sizes and stacking order of overlapping windows within an area, such as a web page. It draws nothing and handles no input.
-- All lengths are in logical pixels.
local M = {}

-- order: 1 is the lowest window.
--: WindowGeometry = { x = Number, y = Number, width = Number, height = Number, order = Number, is_filling = Boolean, is_visible = Boolean }
--: StackedWindow = { id = String, x = Number, y = Number, width = Number, height = Number, is_filling = Boolean }

-- MIN_VISIBLE_LENGTH: How much of a window's top edge always stays inside the area, so that it can be dragged.
local MIN_WIDTH, MIN_HEIGHT, MIN_VISIBLE_LENGTH = 320, 160, 64
-- GAP: The distance of new windows from the edges and from each other. CASCADE_OFFSET: The offset if there is no space beside the active
-- one.
local GAP, CASCADE_OFFSET = 16, 32

local function clamp(value, min_value, max_value)
	--: is(value, Number); is(min_value, Number); is(max_value, Number)
	--: returns(Number)
	return math.max(min_value, math.min(value, max_value))
end

local WindowStack = {}
WindowStack.__index = WindowStack

-- Creates an empty stack for an area of this size.
function M.create_window_stack(width, height)
	--: is(width, Number); is(height, Number)
	--: returns(WindowStack)
	local windows = {} --: is(windows, List(StackedWindow))
	return setmetatable({ width = width, height = height, windows = windows }, WindowStack)
end

function WindowStack:find_window(id)
	--: is(id, String)
	--: returns(Optional(StackedWindow), Number)
	for index, stacked_window in ipairs(self.windows) do if stacked_window.id == id then return stacked_window, index end end
	return nil, 0
end

-- Returns the id of the top window, or nil if there is none.
function WindowStack:get_active_id()
	--: returns(Optional(String))
	local active_window = self.windows[#self.windows]
	return active_window and active_window.id or nil
end

-- Adds a window and makes it active. It's placed beside the previously active one if there is enough space, otherwise offset from it.
function WindowStack:add_window(id, preferred_width, preferred_height)
	--: is(id, String); is(preferred_width, Number); is(preferred_height, Number)
	--: returns()
	local active_window = self.windows[#self.windows]
	local width = clamp(preferred_width, MIN_WIDTH, math.max(MIN_WIDTH, self.width - 2 * GAP))
	local height = clamp(preferred_height, MIN_HEIGHT, math.max(MIN_HEIGHT, self.height - 2 * GAP))
	local x, y = (self.width - width) / 2, (self.height - height) / 2
	if active_window then
		if active_window.x + active_window.width + GAP + width + GAP <= self.width then
			x, y = active_window.x + active_window.width + GAP, active_window.y
		elseif active_window.x - GAP - width >= GAP then
			x, y = active_window.x - GAP - width, active_window.y
		else
			x, y = active_window.x + CASCADE_OFFSET, active_window.y + CASCADE_OFFSET
		end
		if x + width > self.width then x = GAP end
		if y + height > self.height then y = GAP end
	end
	local stacked_window = { id = id, x = math.floor(x), y = math.floor(y), width = math.floor(width), height = math.floor(height),
		is_filling = false }
	--: is(stacked_window, StackedWindow)
	self.windows[#self.windows + 1] = stacked_window
end

-- Removes a window. If it was active, the one below it becomes active.
function WindowStack:remove_window(id)
	--: is(id, String)
	--: returns()
	local _, index = self:find_window(id)
	if index > 0 then table.remove(self.windows, index) end
end

-- Brings a window to the front and makes it active.
function WindowStack:raise_window(id)
	--: is(id, String)
	--: returns()
	local stacked_window, index = self:find_window(id)
	if not stacked_window then return end
	table.remove(self.windows, index)
	self.windows[#self.windows + 1] = stacked_window
end

function WindowStack:move_window(id, x, y)
	--: is(id, String); is(x, Number); is(y, Number)
	--: returns()
	local stacked_window = self:find_window(id)
	if stacked_window then stacked_window.x, stacked_window.y, stacked_window.is_filling = x, y, false end
end

function WindowStack:resize_window(id, x, y, width, height)
	--: is(id, String); is(x, Number); is(y, Number); is(width, Number); is(height, Number)
	--: returns()
	local stacked_window = self:find_window(id)
	if not stacked_window then return end
	-- At the minimum size, the opposite edge stays in place.
	if width < MIN_WIDTH and x ~= stacked_window.x then x = x - (MIN_WIDTH - width) end
	if height < MIN_HEIGHT and y ~= stacked_window.y then y = y - (MIN_HEIGHT - height) end
	stacked_window.x, stacked_window.y, stacked_window.is_filling = x, y, false
	stacked_window.width, stacked_window.height = math.max(MIN_WIDTH, width), math.max(MIN_HEIGHT, height)
end

-- Maximizes a window until it's moved or resized, or restores it.
function WindowStack:set_filling(id, is_filling)
	--: is(id, String); is(is_filling, Boolean)
	--: returns()
	local stacked_window = self:find_window(id)
	if stacked_window then stacked_window.is_filling = is_filling end
end

-- Changes the size of the area. If it shrinks and grows again, windows return to their previous positions.
function WindowStack:set_area_size(width, height)
	--: is(width, Number); is(height, Number)
	--: returns()
	self.width, self.height = width, height
end

-- Returns whether the area is too narrow for two windows beside each other. Then only the active one is shown, and it fills the area.
function WindowStack:shows_single_window()
	--: returns(Boolean)
	return self.width < 2 * MIN_WIDTH + 3 * GAP
end

-- Returns whether some of a window covers some of a lower one. Where only one window is shown, it covers none.
function WindowStack:is_window_over_another(id)
	--: is(id, String)
	--: returns(Boolean)
	local geometry = self:get_window_geometry(id)
	if not geometry or self:shows_single_window() then return false end
	for i = 1, geometry.order - 1 do
		local lower_window = self.windows[i]
		local lower = lower_window and self:get_window_geometry(lower_window.id)
		if lower and geometry.x < lower.x + lower.width and lower.x < geometry.x + geometry.width and geometry.y < lower.y + lower.height and lower.y < geometry.y + geometry.height then return true end
	end
	return false
end

function WindowStack:get_window_geometry(id)
	--: is(id, String)
	--: returns(Optional(WindowGeometry))
	local stacked_window, index = self:find_window(id)
	if not stacked_window then return nil end
	local is_single = self:shows_single_window()
	if is_single or stacked_window.is_filling then
		return { x = 0, y = 0, width = self.width, height = self.height, order = index, is_filling = true,
			is_visible = not is_single or index == #self.windows }
	end
	return { x = clamp(stacked_window.x, MIN_VISIBLE_LENGTH - stacked_window.width, self.width - MIN_VISIBLE_LENGTH),
		y = clamp(stacked_window.y, 0, math.max(0, self.height - MIN_VISIBLE_LENGTH)), width = stacked_window.width,
		height = stacked_window.height, order = index, is_filling = false, is_visible = true }
end

return M
