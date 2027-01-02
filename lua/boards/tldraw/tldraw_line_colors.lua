-- The line colors of tldraw's light theme, in the order and with the names of its color menu. In files, the same names are lowercase
-- with a hyphen instead of a space. This is apart from tldraw_styles.lua because pages load it.
--: local color_choosers = require("ui.color_chooser")

local M = {}

M.TLDRAW_LINE_COLORS = {
	{ label = "Black", color = 0xff1d1d1d },
	{ label = "Grey", color = 0xff9fa8b2 },
	{ label = "Light violet", color = 0xffe085f4 },
	{ label = "Violet", color = 0xffae3ec9 },
	{ label = "Blue", color = 0xff4465e9 },
	{ label = "Light blue", color = 0xff4ba1f1 },
	{ label = "Yellow", color = 0xfff1ac4b },
	{ label = "Orange", color = 0xffe16919 },
	{ label = "Green", color = 0xff099268 },
	{ label = "Light green", color = 0xff4cb05e },
	{ label = "Light red", color = 0xfff87777 },
	{ label = "Red", color = 0xffe03131 },
	{ label = "White", color = 0xffffffff },
} --: is(M.TLDRAW_LINE_COLORS, List(color_choosers.NamedColor))

return M
