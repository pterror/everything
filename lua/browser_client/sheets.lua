-- The style sheets of looks that are only known in the page, such as those of the person's own settings. The server's policy allows no style in the HTML, but these.
--
--   sheets.new(browser, pictures, root) -> wear(page) -> whether the page looks different now. pictures(name): of the pictures that a look names. root: the article that the page is in
local browsers = require("web.browser")
local controls = require("ui.control")
local filling_css = require("ui.object_fit_css")
local looks = require("ui.style_sheets")
local styles = require("ui.style_sheet_css")
local things = require("ui.page_description")
local weak = require("web.weak_map")

local M = {}

--: Known = { name = String }
--: Shared = { all = Map(String, Known) }

-- What the style sheet depends on, besides the look: which kinds of things there are.
local function kinds(thing)
	--: is(thing, things.PageElement)
	--: returns(String)
	local look = thing.style_rule
	local name = thing.discriminator .. " " .. (look and look.name or "")
	if thing.discriminator == "heading" and (thing.page_heading_level or 1) > 1 then name = name .. " below" else end
	if thing.discriminator ~= "group" then return name end
	local all = {} --: is(all, List(String))
	for i, one in ipairs(thing.children) do all[i] = kinds(one) end
	return name .. "(" .. table.concat(all, ",") .. ")"
end

-- Those of pages that are one of several, which share them.
local shared = weak.create() --: is(shared, weak.WeakTable(looks.StyleSheet, Shared))
local count = 0

-- What is in the rows of its main table says so in its rules, and isn't asked for only to be looked at here.
local function without_rows(page)
	--: is(page, things.Page)
	--: returns(things.Page)
	local main = page.main_element --: is(main, things.PageElement)
	if main.discriminator ~= "table" then return page end
	local source = main.item_source
	local empty = { count_items = function() return 0 end, find_key_at = function() return nil end, find_index_of = function() return nil, false end, get_name = function(id) return source.get_name(id) end, is_partially_loaded = source.is_partially_loaded } --: is(empty, controls.ItemSource)
	local whole = { sample_cells = main.sample_cells, discriminator = "table", key = main.key, style_rule = main.style_rule, state_names = main.state_names, row_style_rule = main.row_style_rule, accessible_name = main.accessible_name, columns = main.columns, item_source = empty, content_key = main.content_key, create_row_cells = main.create_row_cells, is_row_draggable = main.is_row_draggable, get_row_state_names = main.get_row_state_names, list_box = main.list_box, shortcuts = main.shortcuts, list_menu_items = main.list_menu_items } --: is(whole, things.TableElement)
	return { list_menu_items = page.list_menu_items, title = page.title, style_sheet = page.style_sheet, header_elements = page.header_elements, main_element = whole, sidebar = page.sidebar, dialogs = page.dialogs }
end

function M.new(browser, pictures, root)
	--: is(browser, browsers.Window); is(pictures, filling_css.GetPictureResource); is(root, browsers.HTMLElement)
	--: returns(Function({ things.Page }, { Boolean }))
	local worn = nil --: is(worn, Optional(String))
	return function(page)
		--: is(page, things.Page)
		local names, of = { kinds(page.main_element) }, shared.get(page.style_sheet) or { all = {} } --: is(names, List(String)); is(of, Shared)
		local side = page.sidebar
		if side then names[#names + 1] = kinds(side) end
		for _, one in ipairs(page.header_elements) do names[#names + 1] = kinds(one) end
		for _, dialog in ipairs(page.dialogs or {}) do for _, one in ipairs(dialog.children) do names[#names + 1] = kinds(one) end end
		shared.set(page.style_sheet, of)
		local key = table.concat(names, ",")
		local known = of.all[key]
		if not known then
			count = count + 1
			local new = { name = "look" .. count } --: is(new, Known)
			known = new
			local sheet = browser.CSSStyleSheet.new()
			sheet.replaceSync(styles.create_css(without_rows(page), pictures, "." .. known.name))
			of.all[key] = known
			browser.document.adoptedStyleSheets.push(sheet)
		end
		if worn == known.name then return false end
		if worn then root.classList.toggle(worn, false) end
		worn = known.name
		root.classList.toggle(worn, true)
		return true
	end
end

return M
