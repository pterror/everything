-- The elements of random descriptions, as text. lua/annotated_lua/javascript/tests runs it in LuaJIT and in a page, where it has to say
-- the same. Fields aren't in it: a page has one of its own. Whatever the keys are, each id is there once, what refers to one finds
-- it, and a thing that is made again alone has the same.
local controls = require("ui.control")
local looks = require("ui.style_sheets")
local markup = require("ui.markup")
local things = require("ui.page_description")

local M = {}

local TEXTS = { "Save", "a & b", "<b>", "日本語", "", "two words", "\"so\"", "😀" }
local KEYS = { "ctrl+s", "shift+page_up", "f5", "alt+enter", "ctrl+shift+left" }
-- Whoever only puts them together, or takes some of what is in them out, gets the same id for different things.
local NAMES = { "a", "b", "a/b", "a-b", "a b", "a+b", "a:b", "a:menu", ":menu", "menu", "main:a", "main", "dialog:a", "a dialog", "a%2Fb", "%", "", "a\tb", "a\nb", "/", "é日" }
local STATES = { "warm", "late" }

local function dice(seed)
	--: is(seed, Number)
	--: returns(Function({ Number }, { Number }))
	local state = seed
	-- A whole number from 1 to n.
	return function(n)
		--: is(n, Number)
		state = state * 16807 % 2147483647
		return state % n + 1
	end
end

local function nothing()
	--: returns()
end

local function piece_text(piece, out, deep)
	--: is(piece, markup.HtmlNode)
	--: is(out, List(String))
	--: is(deep, String)
	--: returns()
	if piece.discriminator == "words" then
		out[#out + 1] = deep .. "'" .. piece.text
		return
	end
	local line, from = deep .. piece.tag, piece.element_origin
	for _, a in ipairs(piece.attributes) do line = line .. " " .. a[1] .. "=" .. a[2] end
	out[#out + 1] = line .. (from and " from " .. from.discriminator or "")
	for _, child in ipairs(piece.children) do piece_text(child, out, deep .. " ") end
end

local REFERS = { popovertarget = true, commandfor = true }
--: is(REFERS, Map(String, Boolean))

local function id_of(piece)
	--: is(piece, Optional(markup.HtmlNode))
	--: returns(Optional(String))
	for _, a in ipairs(piece and piece.discriminator == "element" and piece.attributes or {}) do
		if a[1] == "id" then return a[2] end
	end
	return nil
end

-- again: makes one of them alone, as it says it was made; nothing if it's none that can be.
local function check_ids(pieces, again)
	--: is(pieces, List(markup.HtmlNode))
	--: is(again, Function({ markup.ElementOrigin }, { List(markup.HtmlNode) }))
	--: returns()
	local ids, refers = {}, {}
	--: is(ids, Map(String, Boolean))
	--: is(refers, List(String))
	local function look(piece)
		--: is(piece, markup.HtmlNode)
		--: returns()
		if piece.discriminator == "words" then return end
		local from, id = piece.element_origin, id_of(piece)
		for _, a in ipairs(piece.attributes) do
			if REFERS[a[1]] then refers[#refers + 1] = a[2] end
		end
		if id then
			if ids[id] then error("twice in a page: " .. id, 0) end
			if id == "" or id:find("[ \t\n\r]") then error("no id: '" .. id .. "'", 0) end
			ids[id] = true
			local alone = from and again(from)[1]
			if alone then
				local other = id_of(alone)
				if other ~= id then error("another id when it's made alone: " .. id .. ", " .. (other or "none"), 0) end
			end
		end
		for _, child in ipairs(piece.children) do look(child) end
	end
	for _, piece in ipairs(pieces) do look(piece) end
	for _, id in ipairs(refers) do
		if not ids[id] then error("nothing has the id " .. id, 0) end
	end
end

-- What `count` random things come to.
function M.run(seed, count, line)
	--: is(seed, Number)
	--: is(count, Number)
	--: is(line, Function({ String }, {}))
	--: returns()
	local roll, made = dice(seed), 0
	local plain, looks_of_cell = { name = "plain" }, { name = "a/b" }
	--: is(plain, looks.StyleRule)
	--: is(looks_of_cell, looks.StyleRule)
	local sheet = { several = { name = "several", should_show_all_options = true }, plain = plain }
	--: is(sheet, looks.StyleSheet)
	local function text()
		--: returns(String)
		return TEXTS[roll(#TEXTS)] or ""
	end
	local function look()
		--: returns(Optional(looks.StyleRule))
		local n = roll(3)
		if n == 1 then return sheet.several elseif n == 2 then return sheet.plain end
		return nil
	end
	local function states()
		--: returns(Optional(List(String)))
		if roll(2) == 1 then return nil end
		local out = {}
		--: is(out, List(String))
		for i = 1, roll(2) do out[i] = STATES[i] or "" end
		return out
	end
	-- taken: the keys of those beside it.
	local function name(taken)
		--: is(taken, Map(String, Boolean))
		--: returns(String)
		local key = NAMES[roll(#NAMES + 5)]
		if not key or taken[key] then
			made = made + 1
			key = ("%d of all"):format(made)
		end
		taken[key] = true
		return key
	end
	local function nobody()
		--: returns(Map(String, Boolean))
		local taken = {}
		--: is(taken, Map(String, Boolean))
		return taken
	end
	local function maybe(s)
		--: is(s, String)
		--: returns(Optional(String))
		if roll(2) == 1 then return s end
		return nil
	end

	local function items(deep)
		--: is(deep, Number)
		--: returns(List(things.MenuItem))
		local out, taken = {}, nobody()
		--: is(out, List(things.MenuItem))
		for i = 1, roll(3) do
			local inner = deep < 2 and roll(3) == 1 and items(deep + 1) or nil
			out[i] = { key = name(taken), text = text(), press = nothing, is_disabled = roll(4) == 1, checked_state = roll(2) == 1 and (roll(2) == 1 and "true" or "mixed") or nil, has_separator_above = roll(3) == 1,
				list_submenu_items = inner and function() return inner end or nil, opened_dialog_key = roll(5) == 1 and "a dialog" or nil }
		end
		return out
	end
	local function menu()
		--: returns(Optional(Function({}, { List(things.MenuItem) })))
		if roll(2) == 1 then return nil end
		local all = items(1)
		return function() return all end
	end
	local function source()
		--: returns(controls.ItemSource)
		local keys, taken = {}, nobody()
		--: is(keys, List(String))
		for i = 1, roll(4) - 1 do keys[i] = name(taken) end
		return { count_items = function() return #keys end, find_key_at = function(i) return keys[i] end, find_index_of = function() return 1, false end, get_name = function(key) return key .. "!" end }
	end

	local function thing(deep, taken)
		--: is(deep, Number)
		--: is(taken, Map(String, Boolean))
		--: returns(things.PageElement)
		local kind = roll(deep > 3 and 7 or 10)
		if kind == 9 and roll(5) == 1 then
			local children = {}
			--: is(children, List(things.PageElement))
			for i = 1, roll(4) - 1 do children[i] = thing(deep + 1, taken) end
			return { discriminator = "group", key = "", style_rule = look(), state_names = states(), accessible_name = maybe(text()), children = children }
		end
		local key, own = name(taken), nobody()
		if kind == 1 then return { discriminator = "heading", key = key, style_rule = look(), state_names = states(), text = text() }
		elseif kind == 2 then return { discriminator = "text", key = key, style_rule = look(), state_names = states(), text = text() }
		elseif kind == 3 then return { discriminator = "picture", key = key, style_rule = look(), picture_name = "cat", alternative_text = text() }
		elseif kind == 4 then return { discriminator = "link", key = key, style_rule = look(), text = text(), accessible_name = maybe(text()), picture_name = maybe("cat"), target_url = "https://example.org/?a&b" }
		elseif kind == 5 then
			return { discriminator = "button", key = key, style_rule = look(), state_names = states(), text = text(), accessible_name = maybe(text()), picture_name = maybe("cat"), press = nothing,
				is_disabled = roll(3) == 1, shortcuts = roll(2) == 1 and { KEYS[roll(#KEYS)] or "", "delete" } or nil, list_menu_items = menu(), opened_dialog_key = maybe("a dialog"), closed_dialog_key = maybe("a dialog") }
		elseif kind == 6 then
			local picked = roll(3)
			local checked = picked == 1 and "true" or picked == 3 and "mixed" or "false"
			return { discriminator = "check", key = key, style_rule = look(), state_names = states(), text = text(), checked_state = checked, set_checked = nothing, is_disabled = roll(3) == 1 }
		elseif kind == 7 then
			local all = source()
			return { discriminator = "one_of", key = key, style_rule = look(), accessible_name = text(), item_source = all, selected_key = all.find_key_at(roll(3)), set_selected_key = nothing, is_disabled = roll(3) == 1 }
		elseif kind == 8 then return { discriminator = "unfold", key = key, style_rule = look(), text = text(), is_open = roll(2) == 1, set_open = nothing, content = thing(deep + 1, own) }
		elseif kind == 9 then
			local children = {}
			--: is(children, List(things.PageElement))
			for i = 1, roll(4) - 1 do children[i] = thing(deep + 1, own) end
			return { discriminator = "group", key = key ~= "" and key or "none", style_rule = look(), state_names = states(), accessible_name = maybe(text()), children = children, list_menu_items = menu() }
		end
		local inner, other = thing(4, own), thing(4, nobody())
		local cell = { style_rule = plain, state_names = states(), text = text() }
		--: is(cell, things.TableCell)
		return { discriminator = "table", key = key, style_rule = look(), row_style_rule = look(), accessible_name = text(), columns = { { name = text() }, { name = text() } }, item_source = source(),
			create_row_cells = function() return { cell, { style_rule = cell.style_rule, page_element = inner }, { style_rule = looks_of_cell, page_element = other } } end, list_menu_items = menu(), shortcuts = maybe("x") and { "f2" } or nil }
	end

	for _ = 1, count do
		local out = {}
		--: is(out, List(String))
		local taken = nobody()
		local beside = { thing(1, taken), thing(1, taken) }
		--: is(beside, List(things.PageElement))
		local page = { title = "Things", style_sheet = sheet, header_elements = beside, main_element = thing(1, nobody()),
			dialogs = { { discriminator = "dialog", key = "a dialog", accessible_name = text(), is_open = roll(2) == 1, close = nothing, children = { thing(2, nobody()) } } } }
		--: is(page, things.Page)
		local from, to = roll(2), roll(4)
		local options = { get_picture_resource = function() return { url = "cat.png", width = 32, height = 20 } end, get_visible_rows = function() return from, to end }
		--: is(options, markup.MarkupOptions)
		local pieces = markup.create_body_nodes(page, options)
		check_ids(pieces, function(made_from)
			if made_from.discriminator == "thing" then return markup.create_nodes_from_page_element(page, made_from.page_element, options, made_from.id_prefix) end
			if made_from.discriminator == "row" then return { markup.create_row_from_table(page, made_from.table, made_from.id, 1, options, made_from.id_prefix) } end
			return {}
		end)
		for _, piece in ipairs(pieces) do piece_text(piece, out, "") end
		for _, one in ipairs(out) do line(one) end
	end
end

return M
