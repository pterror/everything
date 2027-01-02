-- The browser's own ways to choose a color.
--
--   color_dialog.new(browser) -> { dialog, pick_color }: as in ui.color_chooser. dialog: <input type="color">, which knows no transparency. pick_color: nil in browsers without EyeDropper, so all but those of Chromium
local browsers = require("web.browser")
local color_choosers = require("ui.color_chooser")
local looks = require("ui.style_sheets")

local M = {}

--: Dialogs = { dialog = color_choosers.ColorDialog, pick_color = Optional(color_choosers.ScreenColorPicker) }

local function shorter(color)
	--: is(color, Number)
	--: returns(String)
	return looks.format_hex_color(255 * 2 ^ 24 + color % 2 ^ 24)
end

function M.new(browser)
	--: is(browser, browsers.Window)
	--: returns(Dialogs)
	local document, eye_dropper = browser.document, browser.EyeDropper
	local last = nil --: is(last, Optional(browsers.HTMLElement))
	return { dialog = function(now, trying, got)
		--: is(now, Number); is(trying, color_choosers.ColorPreviewCallback); is(got, Function({ Number }, {}))
		if last then last.remove() end
		local node, from = document.createElement("input"), document.activeElement
		node.setAttribute("type", "color")
		local input = browser.HTMLInputElement.of(node)
		if not input then return end
		input.value = shorter(now)
		-- The browser opens its dialog beside this.
		local at = from and from.getBoundingClientRect()
		-- Each by itself, as the page's rules allow no style attribute.
		for name, value in pairs({ position = "fixed", opacity = "0", left = tostring(at and at.left or 0) .. "px", top = tostring(at and at.top or 0) .. "px" }) do node.style.setProperty(name, value) end
		node.style.setProperty("pointer-events", "none")
		document.body.append(node)
		last = node
		local function over()
			node.remove()
			if last == node then last = nil end
		end
		node.listen.input(function() trying(looks.parse_hex_color(input.value)) end)
		node.listen.change(function()
			over()
			local color = looks.parse_hex_color(input.value)
			-- Escape in Chromium puts the first one back, which counts as a change there.
			if color and input.value ~= shorter(now) then got(color) else trying(nil) end
		end)
		node.listen.cancel(function()
			over()
			trying(nil)
		end)
		input.showPicker()
	end, pick_color = eye_dropper and function(got)
		--: is(got, Function({ Number }, {}))
		eye_dropper.new().open()["then"](function(result)
			local color = looks.parse_hex_color(result.sRGBHex)
			if color then got(color) end
		-- Canceled with Escape.
		end, function() end)
	end or nil }
end

return M
