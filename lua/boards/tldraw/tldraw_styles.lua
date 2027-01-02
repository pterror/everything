-- How the names of tldraw's styles look (https://tldraw.dev/docs/shapes): the colors of its light theme, and its sizes in pixels.
local boards = require("boards.board")
local storage_limits = require("boards.storage_limits")
local tldraw_line_colors = require("boards.tldraw.tldraw_line_colors")

local M = {}

-- tldraw_line_color: Of lines, outlines and text. pale_fill_color: Of the fill "solid", which is a light tone of the color.
-- hatched_fill_color, lined_fill_color: About what the fills "pattern" and "lined-fill" look like from afar.
--: TldrawColor = {
--:   tldraw_color_name = String, tldraw_line_color = String, pale_fill_color = String, hatched_fill_color = String, lined_fill_color = String,
--:   frame_line_color = String, sticky_note_color = String, highlighter_color = String,
--: }
local LINE_COLORS_BY_NAME = {} --: is(LINE_COLORS_BY_NAME, Map(String, String))
for _, line_color in ipairs(tldraw_line_colors.TLDRAW_LINE_COLORS) do LINE_COLORS_BY_NAME[(line_color.label:lower():gsub(" ", "-"))] = ("#%06x"):format(line_color.color % 0x1000000) end
local function define_tldraw_color(name, pale_fill, hatched_fill, lined_fill, frame_line, sticky_note, highlighter)
	--: is(name, String); is(pale_fill, String); is(hatched_fill, String); is(lined_fill, String); is(frame_line, String); is(sticky_note, String); is(highlighter, String)
	--: returns(TldrawColor)
	return { tldraw_color_name = name, tldraw_line_color = LINE_COLORS_BY_NAME[name] or "#000000", pale_fill_color = pale_fill, hatched_fill_color = hatched_fill, lined_fill_color = lined_fill, frame_line_color = frame_line, sticky_note_color = sticky_note, highlighter_color = highlighter }
end
local BLACK_TLDRAW_COLOR = define_tldraw_color("black", "#e8e8e8", "#dee1e0", "#363636", "#717171", "#fce19c", "#fddd00")
-- In the order in which tldraw offers them.
M.TLDRAW_COLORS = {
	BLACK_TLDRAW_COLOR,
	define_tldraw_color("grey", "#eceef0", "#f1f5f5", "#bbc1c9", "#aaaaab", "#c0cad3", "#cbe7f1"),
	define_tldraw_color("light-violet", "#f5eafa", "#f9f1fd", "#e9abf7", "#e59bf5", "#dfb0f9", "#ff88ff"),
	define_tldraw_color("violet", "#ecdcf2", "#f2e5f7", "#be68d4", "#bc62d3", "#db91fd", "#c77cff"),
	define_tldraw_color("blue", "#dce1f8", "#e3eafb", "#6580ec", "#6681ec", "#8aa3ff", "#10acff"),
	define_tldraw_color("light-blue", "#ddedfa", "#e5f4fd", "#7abaf5", "#6cb2f3", "#9bc4fd", "#00f4ff"),
	define_tldraw_color("yellow", "#f9f0e6", "#fcf6ec", "#f5c27a", "#f3bb6c", "#fed49a", "#fddd00"),
	define_tldraw_color("orange", "#f8e2d4", "#fbebdd", "#ea8643", "#e68544", "#faa475", "#ffa500"),
	define_tldraw_color("green", "#d3e9e3", "#dcf1ea", "#0bad7c", "#37a684", "#6fc896", "#00ffc8"),
	define_tldraw_color("light-green", "#dbf0e0", "#e3f6e8", "#7ec88c", "#6dbe7c", "#98d08a", "#65f641"),
	define_tldraw_color("light-red", "#f4dadb", "#fcefee", "#f99a9a", "#f89090", "#f7a5a1", "#ff7fa3"),
	define_tldraw_color("red", "#f4dadb", "#f8e4e3", "#e75f5f", "#e55757", "#fc8282", "#ff636e"),
	define_tldraw_color("white", "#f5f5f5", "#fcfefd", "#ffffff", "#7d7d7d", "#ffffff", "#ffffff"),
} --: is(M.TLDRAW_COLORS, List(TldrawColor))
local TLDRAW_COLORS_BY_NAME = {} --: is(TLDRAW_COLORS_BY_NAME, Map(String, TldrawColor))
for _, color in ipairs(M.TLDRAW_COLORS) do TLDRAW_COLORS_BY_NAME[color.tldraw_color_name] = color end
-- The fill "semi" and the color of the paper, which is the same for every color.
local PAPER_COLOR = "#fcfffe"
-- Besides "none".
local FILL_STYLE_NAMES = { "fill", "solid", "semi", "pattern", "lined-fill" } --: is(FILL_STYLE_NAMES, List(String))
M.STICKY_NOTE_TEXT_COLOR = "#000000"
M.SHAPE_TEXT_PADDING = 16

--: TldrawSize = {
--:   tldraw_size_name = String, tldraw_line_width = Number, tldraw_text_size = Number, text_size_in_shape = Number, text_size_on_line = Number,
--: }
local MEDIUM_TLDRAW_SIZE = { tldraw_size_name = "m", tldraw_line_width = 3.5, tldraw_text_size = 24, text_size_in_shape = 22, text_size_on_line = 20 } --: is(MEDIUM_TLDRAW_SIZE, TldrawSize)
M.TLDRAW_SIZES = {
	{ tldraw_size_name = "s", tldraw_line_width = 2, tldraw_text_size = 18, text_size_in_shape = 18, text_size_on_line = 18 },
	MEDIUM_TLDRAW_SIZE,
	{ tldraw_size_name = "l", tldraw_line_width = 5, tldraw_text_size = 36, text_size_in_shape = 26, text_size_on_line = 24 },
	{ tldraw_size_name = "xl", tldraw_line_width = 10, tldraw_text_size = 44, text_size_in_shape = 32, text_size_on_line = 28 },
} --: is(M.TLDRAW_SIZES, List(TldrawSize))
M.TEXT_LINE_HEIGHT_FACTOR = 1.35
-- The width of a highlighter stroke, relative to the text size of the same name.
M.HIGHLIGHTER_WIDTH_PER_TEXT_SIZE = 1.12
-- tldraw draws the color twice: behind everything, and lightly in front of it. This is about what both look like together.
M.HIGHLIGHTER_OPACITY = 0.5

-- Returns the color with this name, or black if tldraw has none with this name.
function M.find_tldraw_color(color_name)
	--: is(color_name, Optional(String))
	--: returns(TldrawColor)
	return TLDRAW_COLORS_BY_NAME[color_name or ""] or BLACK_TLDRAW_COLOR
end
function M.is_tldraw_color_name(color_name)
	--: is(color_name, String)
	--: returns(Boolean)
	return TLDRAW_COLORS_BY_NAME[color_name] ~= nil
end

-- Returns the size with this name, or the medium one if there is none.
function M.find_tldraw_size(size_name)
	--: is(size_name, Optional(String))
	--: returns(TldrawSize)
	for _, size in ipairs(M.TLDRAW_SIZES) do if size.tldraw_size_name == size_name then return size end end
	return MEDIUM_TLDRAW_SIZE
end

-- A stroke with is_free is drawn 2.5 times as wide as its line_width says (boards.item_renderer), and tldraw draws the freehand strokes of a
-- size one pixel wider than its other lines.
function M.get_freehand_line_width(size)
	--: is(size, TldrawSize)
	--: returns(Number)
	return (size.tldraw_line_width + 1) / 2.5
end
function M.get_highlighter_line_width(size)
	--: is(size, TldrawSize)
	--: returns(Number)
	return size.tldraw_text_size * M.HIGHLIGHTER_WIDTH_PER_TEXT_SIZE / 2.5
end

-- Returns the color of a fill, or nil if nothing is filled.
function M.find_fill_color(fill_name, color)
	--: is(fill_name, Optional(String)); is(color, TldrawColor)
	--: returns(Optional(String))
	if fill_name == "solid" then return color.pale_fill_color
	elseif fill_name == "semi" then return PAPER_COLOR
	elseif fill_name == "fill" then return color.tldraw_line_color
	elseif fill_name == "pattern" then return color.hatched_fill_color
	elseif fill_name == "lined-fill" then return color.lined_fill_color end
	return nil
end

local function find_color_by_field(get_field, color)
	--: is(get_field, Function({ TldrawColor }, { String })); is(color, Optional(String))
	--: returns(String)
	local fields, name_by_field = {}, {} --: is(fields, List(String)); is(name_by_field, Map(String, String))
	for i, candidate in ipairs(M.TLDRAW_COLORS) do
		local field = get_field(candidate)
		fields[i], name_by_field[field] = field, name_by_field[field] or candidate.tldraw_color_name
	end
	return name_by_field[storage_limits.find_nearest_color(fields, color) or ""] or "black"
end
-- Each returns the name of the color that looks most like this one.
function M.find_nearest_line_color_name(color)
	--: is(color, Optional(String))
	--: returns(String)
	return find_color_by_field(function(candidate) return candidate.tldraw_line_color end, color)
end
function M.find_nearest_sticky_note_color_name(color)
	--: is(color, Optional(String))
	--: returns(String)
	return find_color_by_field(function(candidate) return candidate.sticky_note_color end, color)
end
function M.find_nearest_highlighter_color_name(color)
	--: is(color, Optional(String))
	--: returns(String)
	return find_color_by_field(function(candidate) return candidate.highlighter_color end, color)
end
function M.is_highlighter_color(color)
	--: is(color, Optional(String))
	--: returns(Boolean)
	for _, candidate in ipairs(M.TLDRAW_COLORS) do if candidate.highlighter_color == color then return true end end
	return false
end
-- Returns the name of tldraw's fill style that looks most like this fill. name_before: preferred if it looks the same as another one.
function M.find_nearest_fill_style_name(fill_color, line_color, name_before)
	--: is(fill_color, Optional(String)); is(line_color, TldrawColor); is(name_before, Optional(String))
	--: returns(String)
	if not fill_color then return "none" end
	if name_before and M.find_fill_color(name_before, line_color) == fill_color then return name_before end
	local fill_colors, name_by_fill_color = {}, {} --: is(fill_colors, List(String)); is(name_by_fill_color, Map(String, String))
	for i, name in ipairs(FILL_STYLE_NAMES) do
		local candidate = M.find_fill_color(name, line_color) or ""
		fill_colors[i], name_by_fill_color[candidate] = candidate, name_by_fill_color[candidate] or name
	end
	return name_by_fill_color[storage_limits.find_nearest_color(fill_colors, fill_color) or ""] or "fill"
end

-- Returns the size and the scale with which something is this wide. scale_before: preferred if it fits. get_width: what is this wide.
-- can_scale: whether another scale than scale_before can be stored.
function M.find_size_and_scale(get_width, width, scale_before, can_scale)
	--: is(get_width, Function({ TldrawSize }, { Number })); is(width, Number); is(scale_before, Number); is(can_scale, Boolean)
	--: returns(TldrawSize, Number)
	local function find_nearest(scale)
		--: is(scale, Number)
		--: returns(TldrawSize, Number)
		local nearest, least_difference = M.find_tldraw_size("m"), math.huge
		for _, size in ipairs(M.TLDRAW_SIZES) do
			local difference = math.abs(math.log(get_width(size) * scale / width))
			if difference < least_difference then nearest, least_difference = size, difference end
		end
		return nearest, least_difference
	end
	if width <= 0 then return M.find_tldraw_size("m"), scale_before end
	local size, difference = find_nearest(scale_before)
	if difference < 0.001 or not can_scale then return size, scale_before end
	size, difference = find_nearest(1)
	return size, difference < 0.001 and 1 or width / get_width(size)
end

-- can_scale_sizes: whether the file's version has the scale of shapes.
function M.create_tldraw_storage_limits(can_scale_sizes, linkable_item_kinds)
	--: is(can_scale_sizes, Boolean); is(linkable_item_kinds, List(String))
	--: returns(boards.StorageLimits)
	local styles = { line_and_fill_colors = {}, sticky_note_colors = {}, highlighter_colors = {}, text_sizes_in_shapes = {}, text_sizes_on_lines = {}, freehand_line_widths = {}, highlighter_line_widths = {}, can_scale_sizes = can_scale_sizes,
		has_rounded_rectangles = false, linkable_item_kinds = linkable_item_kinds, link_prefixes = { "https://", "http://", "mailto:" } } --: is(styles, boards.StorageLimits)
	local function add_fill(color, fill_kind)
		--: is(color, TldrawColor); is(fill_kind, String)
		--: returns()
		styles.line_and_fill_colors[#styles.line_and_fill_colors + 1] = { storable_line_color = color.tldraw_line_color, storable_fill_color = M.find_fill_color(fill_kind, color) or "", fill_kind = fill_kind }
	end
	for i, color in ipairs(M.TLDRAW_COLORS) do
		for _, fill_kind in ipairs(FILL_STYLE_NAMES) do add_fill(color, fill_kind) end
		styles.sticky_note_colors[i], styles.highlighter_colors[i] = color.sticky_note_color, color.highlighter_color
	end
	for i, size in ipairs(M.TLDRAW_SIZES) do
		styles.text_sizes_in_shapes[i] = { storable_line_width = size.tldraw_line_width, storable_text_size = size.text_size_in_shape }
		styles.text_sizes_on_lines[i] = { storable_line_width = size.tldraw_line_width, storable_text_size = size.text_size_on_line }
		styles.freehand_line_widths[i], styles.highlighter_line_widths[i] = M.get_freehand_line_width(size), M.get_highlighter_line_width(size)
	end
	return styles
end

return M
