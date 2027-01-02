-- What pages.html makes of random pages, and what it leaves of those that want to run something, next to Chromium. SEED chooses the pages, PAGES how many.
local support = ...
local eq = support.eq
local html = require("pages.html")
local json = require("web.json")
local tree = require("pages.dom_tree")
local shared = support.load("pages/lines.lua")
local joined, lines_of, text_in, list_in = shared.joined, shared.lines_of, shared.text_in, shared.list_in

local T = {}

local random_from = require("pdog_tests.seeded_random_integers")

local function words_of(text)
	--: is(text, String)
	--: returns(List(String))
	local all = {}
	--: is(all, List(String))
	for one in text:gmatch("%S+") do all[#all + 1] = one end
	return all
end

-- Which elements a page is made of: one with all sorts has few that matter to each other. Not in here is what Chromium 158 does otherwise than the standard and its tests, which we follow:
-- <search> isn't special there, so that a <li> closes one around it; a zero byte right after "<" is shown, and one before anything else doesn't begin the <body>.
local KINDS = {
	words_of("table tr td th tbody thead tfoot caption colgroup col table tr td b i a p div form input select template style script"),
	words_of("a b i u em font nobr code p div a b i nobr span li ul button object marquee h1 h2 address"),
	words_of("p div ul ol li dl dt dd h1 h3 pre blockquote section main button form br hr img textarea address span b listing"),
	words_of("svg math foreignObject desc title mi mo mtext annotation-xml mglyph malignmark path style script p b table td div font clipPath image a"),
	words_of("select option optgroup hr input button div p table tr td b keygen textarea span selectedoption datalist svg"),
	words_of("html head body frameset frame noframes title meta link base style script noscript template bgsound p b table div plaintext"),
	words_of("ruby rb rt rtc rp p b span template div details summary dialog menu nav xmp iframe noembed video source track param embed object applet image wbr area center custom-tag"),
	words_of("template table tr td tbody col colgroup caption b p div form template select option svg"),
}
local ATTRIBUTES = { ' id="a"', " class=b", " a='1' b=2 a=3", ' href="?a=1&copy=2&amp;b&lt=3"', " checked", ' type="hidden"', ' type=text', ' encoding="text/html"', ' viewbox="0 0 1 1" xlink:href=x definitionurl=y',
	" color=red", ' title="&notit; &#x80; &hellip"', " /", ' A="Ä&nbsp"', " =x", ' a"b=c', " a = b", ' onclick="x()"', ' href=" java\tscript:x()"', ' title="</style></title><img src=x onerror=y()>"', '\n\tstyle\r\n=\r\n"a\rb"' }
local TEXTS = { "x", "Hello", " ", "\n", "\r\n", "  \t", " y ", "&amp;", "&notin;&notit;", "&#0;&#x41;&#128;&#xD800;", "&AMP", "&nosuch;", "a<b", "<", "<3", "&", "x\0y", "ä😀", "-->", "]]>", "\f" }
local ODD = { "<!-- c -->", "<!---->", "<!-->", "<!--->x", "<!-- a -- b --!>", "<!doctype html>", "<!x>", "</>", "</ x>", "<?php a > b ?>", "<?xml version='1.0'?>", "<![CDATA[a<b>\0]]>", "<![CDATA[ ]]>", "<!--[if mso]><p>x<![endif]-->", "<a b", "<!--<script>",
	"</script x>", "</br>", "</p>", "</body>", "</html>", "</title>", "</style>", "</textarea>", "</xmp>", "<!DOCTYPE html PUBLIC \"-//W3C//DTD HTML 4.01 Transitional//EN\">" }

local function random_page(random)
	--: is(random, Function({ Number }, { Number }))
	--: returns(String)
	local kind = KINDS[random(#KINDS)] or {}
	local parts, open = {}, {}
	--: is(parts, List(String)); is(open, List(String))
	local function one_of(all)
		--: is(all, List(String))
		--: returns(String)
		return all[random(#all)] or ""
	end
	if random(3) > 1 then parts[1] = "<!DOCTYPE html>" end
	for _ = 1, random(40) do
		local what = random(20)
		if what <= 9 then
			local name = random(12) == 1 and one_of(KINDS[random(#KINDS)] or {}) or one_of(kind)
			open[#open + 1] = name
			parts[#parts + 1] = "<" .. (random(20) == 1 and name:upper() or name) .. (random(4) == 1 and one_of(ATTRIBUTES) or "") .. (random(30) == 1 and "/>" or ">")
		elseif what <= 13 then
			-- Mostly what is open, but not always the last.
			local name = random(5) == 1 and one_of(kind) or #open > 0 and open[math.max(1, #open + 1 - random(3))] or one_of(kind)
			parts[#parts + 1] = "</" .. name .. ">"
		elseif what <= 18 then parts[#parts + 1] = one_of(TEXTS)
		else parts[#parts + 1] = one_of(ODD) end
	end
	return table.concat(parts)
end

-- What a browser makes of pages, each as the kind of layout and the lines of its tree.
local function read_by_browser(pages, kind, variable, ...)
	--: is(pages, List(String)); is(kind, String); is(variable, String)
	local bun = support.program("BUN", "bun")
	local browser = support.program(variable, ...)
	local quoted = {}
	--: is(quoted, List(String))
	for i, page in ipairs(pages) do quoted[i] = json.serialize_text(page) end
	local directory = support.directory()
	directory.write("pages.json", "[" .. table.concat(quoted, ",") .. "]")
	local went_well, printed = support.run(300, bun, support.root .. "/data/tests/pages/parsed.mjs", kind, browser, directory.path)
	local trees = went_well and directory.read("trees.json") or ""
	directory.remove()
	assert(went_well, printed)
	local all = {}
	--: is(all, List(String))
	for i, one in ipairs(list_in(json.parse(trees))) do all[i] = text_in(one) end
	eq(#all, #pages, "the pages that the browser read")
	return all
end

local function random_pages()
	--: returns(List(String))
	local random, pages = random_from(support.setting("SEED", 1)), {}
	--: is(pages, List(String))
	for i = 1, support.setting("PAGES", 400) do pages[i] = random_page(random) end
	return pages
end

-- With PAGES=20000 SEED=2 in the environment there are more and others, of which about one in a thousand differs, where Chromium 158 does otherwise than the standard says:
-- after "<foreignObject><svg>" (or another name with a large letter in SVG, outside of it), "</foreignObject>" ends nothing. In a template, "</form>" doesn't end what is open in the form,
-- "</title></br>" makes a <br>, and spaces between what is misplaced in a table stand in another element. A zero byte is shown in "<math><mi><![CDATA[".
function T.random_pages_are_what_chromium_makes_of_them()
	local pages = random_pages()
	-- Deeper than what is laid out: Chromium has the rest beside, too.
	pages[#pages + 1] = ("<div>"):rep(600) .. "x<p>y<b>z" .. ("</div>"):rep(80) .. "a"
	local trees, wrong = read_by_browser(pages, "chromium", "CHROMIUM", "chromium"), {}
	--: is(wrong, List(String))
	for i, source in ipairs(pages) do
		local page, contents = html.parse_page(source)
		local top = tree.create_element("", {}, -1, "html")
		tree.append_child(top, page.root)
		local got = (page.quirks_mode == "quirks" and "BackCompat" or "CSS1Compat") .. "\n" .. joined(lines_of(top, contents, 0))
		if got ~= trees[i] then wrong[#wrong + 1] = source .. "\n" .. got .. "\nand not\n" .. (trees[i] or "") end
	end
	eq((table.concat(wrong, "\n\n"):gsub("%z", "\\0")), "", #wrong .. " of the pages")
end

-- What makes a page do something, as a line of its tree.
local function is_loud(line)
	--: is(line, String)
	--: returns(Boolean)
	local element = line:match("^ *<%a* ?([^ ]+)>$")
	if element then
		for _, name in ipairs({ "script", "base", "link", "object", "embed", "applet", "iframe", "frame", "noscript", "template" }) do
			if element == name then return true end
		end
		return false
	end
	return line:find("^ *on%a+=") ~= nil or line:find('^ *href=" *java%s*script:') ~= nil
end

function T.a_quieted_page_is_quiet_in_chromium()
	local pages, loud, before = random_pages(), {}, 0
	--: is(loud, List(String))
	for i, source in ipairs(pages) do
		local page = html.parse_page(source)
		local top = tree.create_element("", {}, -1, "html")
		tree.append_child(top, page.root)
		if ("\n" .. joined(lines_of(top, {}, 0))):find("\n *<script>") then before = before + 1 end
		pages[i] = html.serialize(html.sanitize_page(page).root)
	end
	assert(before > 0, "no page has a script")
	-- Ways around it that were found in others: what is text in one place is a tag in another.
	for _, source in ipairs({ '<form><math><mtext></form><form><mglyph><style></math><img src onerror=x()>', '<svg></p><style><a title="</style><img src onerror=x()>">', '<noscript><p title="</noscript><img src onerror=x()>">',
		'<math><mtext><table><mglyph><style><!--</style><img title="--&gt;&lt;img src onerror=x()&gt;">', '<xmp><p title="</xmp><script>x()</script>">', '<svg><style>&lt;/style>&lt;script>x()&lt;/script>', '<plaintext><script>x()</script>',
		'<svg><a><animate attributeName=href values=javascript:x() /></a>', '<svg:script>x()</svg:script>', '<style>a::after { content: "</styl" "<script>x()" }</style>' }) do pages[#pages + 1] = html.serialize(html.sanitize_page((html.parse_page(source))).root) end
	for i, lines in ipairs(read_by_browser(pages, "chromium", "CHROMIUM", "chromium")) do
		for line in lines:gmatch("[^\n]+") do
			if is_loud(line) then loud[#loud + 1] = line .. " in " .. (pages[i] or "") end
		end
	end
	eq((table.concat(loud, "\n\n"):gsub("%z", "\\0")), "", #loud .. " loud lines")
end

return T
