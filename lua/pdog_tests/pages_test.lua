-- Web pages: as the site sends them, on a made-up site (lua/pdog_tests/made_up_site.lua). And the HTML reader and addresses for themselves.
local addresses = require("net.urls")
local structured_data = require("pages.structured_data")
local html = require("pages.html")
local json = require("web.json")
local made_up_site = require("pdog_tests.made_up_site")
local webdriver_page_loader = require("pages.webdriver_page_loader")
local neighbors = require("pdog_tests.neighbors")
local support = ...
local eq = support.eq

local read_html
local function reader()
	read_html = read_html or html.create_xml_tree_parser(support.read(support.root .. "/data/net/html-entities.txt"))
	return read_html
end
local function visitor(world, port, has_cookies)
	return require("net.url_fetcher").create_url_fetcher({ dependencies = world.tools, headers = { { "User-Agent", "made up" } }, has_cookies = has_cookies, get_allowed_connector = function(scheme, host, to) return scheme == "http" and (host == "127.0.0.1" or host == "localhost") and world.to(to) or nil end })
end

local FRONT = [[<!DOCTYPE html><html lang="en"><head><meta charset=utf-8><title>News &amp; more</title>
<link rel="alternate" type="application/atom+xml" title="All" href="feed.xml"><link rel=stylesheet href=x.css>
<meta property="og:type" content="website"><meta property="og:title" content="Made up">
<script type="application/ld+json">{"@context":"https://schema.org","@graph":[{"@type":"Event","name":"Concert","startDate":"2026-03-02T20:00:00+01:00","location":{"@type":"Place","name":"Hall"},"offers":{"price":12.5}}]}</script>
<style>p { color: red }</style></head><body><h1>Hello&nbsp;there</h1><p>One<br>two <b>three</b><p>Four <a href="../b?x=1&amp;y=2#z">the <i>other</i></a>
<div hidden>secret</div><ul><li>a<li>b</ul><table><tr><td>1<td>2<tr><td>3</table>
<div itemscope itemtype="https://schema.org/Product"><span itemprop="name">Tea</span><div itemprop="offers" itemscope itemtype="https://schema.org/Offer"><meta itemprop="price" content="3.50"></div></div>
<form action="/login" method="post" name="login"><label>User <input name="user" required></label><label for=p>Password</label><input id=p type=password name=password><input type=hidden name=token value="a&b">
<label><input type=checkbox name=stay value=yes checked> Stay</label><button>Log in</button></form>
<form action="search"><input name=q placeholder="Search" value="old"><select name=where><option value=a>Here<option value=b selected>There</select><textarea name=t>
x</textarea><input type=radio name=r value=1 checked><input type=radio name=r value=2><input type=submit name=go value=Go></form></body></html>]]

local function site(world)
	return made_up_site(world, function(request)
		local path = request.target:gsub("[?#].*$", "")
		local page = { ["Content-Type"] = "text/html; charset=utf-8" }
		if path == "/a/front" then return 200, page, FRONT end
		if path == "/b" then return 200, page, "<title>B</title><p>" .. request.target:gsub("&", "&amp;") end
		if path == "/old" then return 302, { Location = "/a/front" }, "" end
		if path == "/round" then return 302, { Location = "/round" }, "" end
		if path == "/login" then
			if request.body ~= "user=%C3%A4+b&password=s%26t&token=a%26b&stay=yes" then return 200, page, "<title>wrong</title>" .. request.body:gsub("&", "&amp;") end
			return 303, { Location = "/inside", ["Set-Cookie"] = { "session=1; Path=/; HttpOnly", "other=2; Path=/elsewhere" } }, ""
		end
		if path == "/inside" then return request.headers.cookie == "session=1" and 200 or 403, page, "<title>Inside</title>" .. (request.headers.cookie or "nobody") end
		if path == "/a/search" then return 200, page, "<title>Found</title>" .. request.target:gsub("&", "&amp;") end
		if path == "/scripted" then return 200, page, "<title>x</title><p id=a>without</p><script>setTimeout(() => { document.getElementById('a').textContent = 'by a script'; document.title = 'y' }, 50)</script>" end
		if path == "/western" then return 200, { ["Content-Type"] = "text/html; charset=iso-8859-1" }, "<title>\228</title>" end
		if path == "/busy" then return 503, page, "later" end
		return 404, page, "<title>nothing</title>"
	end)
end

local IMPLS, CHECKS = {}, {}
function IMPLS.as_sent(world)
	local own = site(world)
	return { site = own, web = require("pages.http_page_loader").create_page_loader({ event_loop = world.tools, url_fetcher = visitor(world, own.port, true), parse_html = reader(), max_bytes = 1e6 }) }
end

local function open(world, own, path) return world.value(function(told) return own.web.load_page("http://127.0.0.1:" .. own.site.port .. path, told) end) end
local function why(world, own, path) return world.ask(function(told) return own.web.load_page("http://127.0.0.1:" .. own.site.port .. path, told) end).discriminator end

function CHECKS.what_is_on_a_page(world, own)
	local page = open(world, own, "/old")
	eq(page.url, "http://127.0.0.1:" .. own.site.port .. "/a/front")
	eq(page.title, "News & more")
	eq(page.language, "en")
	assert(page.text:find("Hello\194\160there\nOne\ntwo three\nFour the other\na\nb\n1\t2\n3\nTea", 1, true), page.text)
	assert(not page.text:find("secret") and not page.text:find("color"), page.text)
	eq(#page.links, 1)
	eq(page.links[1].text, "the other")
	eq(page.links[1].url, "http://127.0.0.1:" .. own.site.port .. "/b?x=1&y=2#z")
	local other = world.value(page.links[1].load_target_page)
	eq(other.title, "B")
	assert(other.text:find("/b?x=1&y=2", 1, true), other.text)
	eq(page.feeds[1].title, "All")
	eq(page.feeds[1].url, "http://127.0.0.1:" .. own.site.port .. "/a/feed.xml")
	local by_kind = {}
	for _, one in ipairs(page.structured_data_items) do by_kind[one.item_types[1]] = one end
	eq(structured_data.find_property_text(by_kind.Event, "name"), "Concert")
	eq(structured_data.find_property_text(structured_data.find_nested_item(by_kind.Event, "location"), "name"), "Hall")
	eq(structured_data.find_property_text(structured_data.find_nested_item(by_kind.Event, "offers"), "price"), "12.5")
	eq(structured_data.find_property_text(by_kind.Product, "name"), "Tea")
	eq(structured_data.find_property_text(structured_data.find_nested_item(by_kind.Product, "offers"), "price"), "3.50")
	eq(structured_data.find_property_text(by_kind["og:website"], "og:title"), "Made up")
end

function CHECKS.forms(world, own)
	local page = open(world, own, "/a/front")
	eq(#page.forms, 2)
	local login, search = page.forms[1], page.forms[2]
	eq(login.name, "login")
	eq(login.submit_button_label, "Log in")
	eq(#login.fields, 3)
	local user, password, stay = login.fields[1], login.fields[2], login.fields[3]
	eq(user.label .. "|" .. password.label .. "|" .. stay.label, "User|Password|Stay")
	eq(password.discriminator .. " " .. stay.discriminator .. " " .. tostring(stay.is_preselected), "password checkbox true")
	eq(world.ask(function(told) return login.submit({}, told) end).discriminator, "failed")
	eq(why(world, own, "/inside"), "failed")
	local inside = world.value(function(told) return login.submit({ { field = user, values = { "ä b" } }, { field = password, values = { "s&t" } } }, told) end)
	eq(inside.title, "Inside")
	eq(inside.url, "http://127.0.0.1:" .. own.site.port .. "/inside")
	eq(open(world, own, "/inside").title, "Inside")
	eq(search.fields[1].label, "Search")
	eq(search.fields[2].choices[2].text, "There")
	eq(search.fields[2].value, "b")
	eq(search.fields[3].value, "x")
	eq(#search.fields[4].choices, 2)
	eq(world.ask(function(told) return search.submit({ { field = search.fields[2], values = { "c" } } }, told) end).discriminator, "failed")
	eq(world.ask(function(told) return search.submit({ { field = user, values = { "c" } } }, told) end).discriminator, "failed")
	local found = world.value(function(told) return search.submit({ { field = search.fields[1], values = { "new & old" } }, { field = search.fields[2], values = { "a" } }, { field = search.fields[4], values = { "2" } } }, told) end)
	eq(found.title, "Found")
	assert(found.text:find("/a/search?q=new+%26+old&where=a&t=x&r=2&go=Go", 1, true), found.text)
end

function CHECKS.what_does_not_come(world, own)
	eq(why(world, own, "/nothing"), "failed")
	eq(why(world, own, "/busy"), "not now")
	eq(why(world, own, "/round"), "failed")
	eq(open(world, own, "/western").title, "ä")
	eq(open(world, own, "/scripted").text, "without")
	for _, text in ipairs({ "nothing", "file:///etc/passwd", "http://made-up.invalid/" }) do eq(world.ask(function(told) return own.web.load_page(text, told) end).discriminator, "failed", text) end
	local result = nil
	local running = own.web.load_page("http://127.0.0.1:" .. own.site.port .. "/a/front", function(one) result = one end)
	running.cancel()
	world.run(function() return result end)
	eq(result.discriminator, "stopped")
	eq(open(world, own, "/a/front").title, "News & more")
	own.site.close()
	eq(why(world, own, "/a/front"), "not now")
end

local tests = neighbors.each(support, IMPLS, CHECKS)

function tests.reading_html_that_is_wrong()
	local read = reader()
	local function shown(element)
		local all = {}
		for _, node in ipairs(element.nodes) do all[#all + 1] = node.discriminator == "text" and node.text or node.element.name .. "(" .. shown(node.element) .. ")" end
		return table.concat(all, " ")
	end
	for text, wanted in pairs({
		["<p>a<p>b"] = "p(a) p(b)", ["<b>a<i>b</b>c"] = "b(a i(b)) c", ["a<b"] = "a", ["a < b"] = "a  <  b", ["<img src=x>a"] = "img() a", ["<br/>a</br>"] = "br() a br()", ["<ul><li>a<ul><li>b</ul><li>c</ul>"] = "ul(li(a ul(li(b))) li(c))",
		["<select><option>a<option>b</select>c"] = "select(option(a) option(b)) c", ["<script>if (a < b) '</p>'</script>x"] = "script(if (a < b) '</p>') x", ["<!-- <p> -->a<!-->b"] = "a b", ["<!DOCTYPE html><html><body>a</body></html>"] = "html(body(a))",
		["<table><tr><td><table><tr><td>1</table><td>2</table>"] = "table(tr(td(table(tr(td(1)))) td(2)))", ["</p>a</b>"] = "a", ["<title>a &amp; <b></title>"] = "title(a & <b>)", ["<a href='x'title=\"y\">b</a>"] = "a(b)", ["<p"] = "", ["<script>a"] = "script(a)" }) do
		eq(shown(read(text)), wanted, text)
	end
	for text, wanted in pairs({ ["&auml;&#228;&#xE4;&#xe4"] = "ääää", ["&copy2026 &notit; &zothing; &"] = "©2026 ¬it; &zothing; &", ["&#128;&#0;&#99999999;"] = "€\239\191\189\239\191\189", ["&lt;b&gt;"] = "<b>", ["&NotEqualTilde;"] = "≂̸" }) do eq(html.get_visible_text(read(text)), wanted, text) end
	eq(read("<a href=\"?a=1&copy=2&amp;b\" HREF=x>").nodes[1].element.attributes.href, "?a=1&copy=2&b")
	eq(html.get_visible_text(read("<pre>a  b\n c</pre>d")), "a  b\n c\nd")
	-- However deep, it ends.
	eq(#html.get_visible_text(read(("<div>"):rep(100000) .. "x")), 1)
	-- Whatever comes.
	local state = 7
	local pieces = { "<", ">", "</", "p", "table", "td", " ", "=", '"', "'", "a", "&", ";", "#", "!--", "-->", "script", "/", "\n", "\0", "\255" }
	for _ = 1, 300 do
		local parts = {}
		for i = 1, 60 do
			state = (state * 16807) % 2147483647
			parts[i] = pieces[state % #pieces + 1]
		end
		html.get_visible_text(read(table.concat(parts)))
	end
end

-- RFC 3986, section 5.4.
function tests.addresses_within_addresses()
	local base = addresses.parse_url("http://a/b/c/d;p?q")
	for text, wanted in pairs({ g = "http://a/b/c/g", ["./g"] = "http://a/b/c/g", ["g/"] = "http://a/b/c/g/", ["/g"] = "http://a/g", ["//g"] = "http://g/", ["?y"] = "http://a/b/c/d;p?y", ["g?y"] = "http://a/b/c/g?y", ["#s"] = "http://a/b/c/d;p?q#s", ["g?y#s"] = "http://a/b/c/g?y#s",
		[";x"] = "http://a/b/c/;x", [""] = "http://a/b/c/d;p?q", ["."] = "http://a/b/c/", ["./"] = "http://a/b/c/", [".."] = "http://a/b/", ["../g"] = "http://a/b/g", ["../.."] = "http://a/", ["../../g"] = "http://a/g", ["../../../g"] = "http://a/g", ["/./g"] = "http://a/g", ["/../g"] = "http://a/g",
		["g."] = "http://a/b/c/g.", ["..g"] = "http://a/b/c/..g", ["./../g"] = "http://a/b/g", ["g/./h"] = "http://a/b/c/g/h", ["g/../h"] = "http://a/b/c/h", ["g?y/./x"] = "http://a/b/c/g?y/./x", ["mailto:x@y"] = "mailto:x@y", ["HTTPS://A:443/x y"] = "https://a/x%20y", ["http://a:81"] = "http://a:81/" }) do
		eq(addresses.serialize_url(addresses.resolve_reference(base, text)), wanted, text)
	end
	for _, text in ipairs({ "", "a/b", "http://", "http:///x", "http://a b/", "https://[::1" }) do eq(addresses.parse_url(text), nil, text) end
	eq(addresses.parse_url("http://[::1]:8080/").port, 8080)
	eq(addresses.parse_url("http://user:pass@a/").host, "a")
end

function tests.relative_urls_between_addresses()
	for _, case in ipairs({
		{ "http://a/b/c", "http://a/b/d", "d" }, { "http://a/b/c", "http://a/b/c", "c" }, { "http://a/b/c", "http://a/b/", "./" }, { "http://a/b/c", "http://a/", "../" }, { "http://a/b/c", "http://a/b", "../b" }, { "http://a/", "http://a/b/c", "b/c" },
		{ "http://a/b/c/d", "http://a/b/e/f", "../e/f" }, { "http://a/b/", "http://a/bc/d", "../bc/d" }, { "http://a/b/c", "http://a/b/d?x#y", "d?x#y" }, { "http://a/b/c", "http://a/b/c#y", "#y" }, { "http://a/b/c?q", "http://a/b/c#y", "c#y" }, { "http://a/b/c?q#z", "http://a/b/c?q#y", "#y" },
		{ "http://a/b/c", "http://a/b/x:y", "./x:y" }, { "http://a/b/c", "http://a/b//d", ".//d" }, { "http://a/b//c", "http://a/b/d", "../d" }, { "http://a/b", "https://a/b", "https://a/b" }, { "http://a/b", "http://a:81/b", "http://a:81/b" },
		{ "http://a/b", "mailto:x@y", "mailto:x@y" }, { "mailto:x@y", "mailto:z@y", "mailto:z@y" }, { "file:///a/b", "file:///a/c%20d", "c%20d" },
	}) do
		local base, target = addresses.parse_url(case[1]), addresses.parse_url(case[2])
		local relative_url = addresses.create_relative_url(base, target)
		eq(relative_url, case[3], case[1] .. " to " .. case[2])
		eq(addresses.serialize_url(addresses.resolve_reference(base, relative_url)), case[2], "it leads back to " .. case[2])
	end
end

function tests.links_lead_to_the_same_files_after_a_move()
	local new_path_by_path = { ["/docs/a.md"] = "/a.html", ["/docs/sub/b%20c.md"] = "/sub/b%20c.html", ["/docs/stays.png"] = "/docs/stays.png" }
	local function find_url_after_move(url)
		if url.host ~= "h" then return url end
		local new_path = new_path_by_path[url.path]
		return new_path and addresses.parse_url("http://h" .. new_path .. "?ignored#ignored")
	end
	for _, case in ipairs({
		{ "sub/b c.md", "sub/b%20c.html" }, { "sub/b%20c.md?q#f", "sub/b%20c.html?q#f" }, { "#f", "#f" }, { "a.md", "a.html" }, { "stays.png", "docs/stays.png" }, { "/docs/stays.png", "/docs/stays.png" },
		{ "http://h/docs/a.md#f", "#f" }, { "https://Other.example/x y", "https://Other.example/x y" }, { "mailto:x@y", "mailto:x@y" }, { "gone.md", nil }, { "http://", nil },
	}) do
		eq(addresses.find_link_destination_after_move(case[1], addresses.parse_url("http://h/docs/a.md"), addresses.parse_url("http://h/a.html"), find_url_after_move), case[2], case[1])
	end
	local relative_destination = addresses.find_link_destination_after_move("../stays.png", addresses.parse_url("http://h/docs/sub/b%20c.md"), addresses.parse_url("http://h/docs/other/b.html"), find_url_after_move)
	eq(relative_destination, "../stays.png", "a link that is still right stays as it is written")
end

-- Submits a form in a made-up browser that stops answering after submitted_page_call_limit calls about the page after it. Returns how the submission ends.
local function submit_form_in_failing_browser(submitted_page_call_limit, is_canceled_after_submission)
	local now_ms, scheduled, is_submitted, submitted_page_calls, running_submission = 0, {}, false, 0, nil
	local function schedule(handler, time_ms) scheduled[#scheduled + 1] = { handler = handler, time_ms = time_ms or now_ms } end
	local function answer_call(operation_name, call_arguments)
		if operation_name == "newSession" then return [[{"value":{"sessionId":"made-up","capabilities":{}}}]] end
		if operation_name == "navigateTo" then return [[{"value":null}]] end
		if operation_name == "getPageSource" then return [[{"value":"<title>Form</title><form><input name=q><button>Send</button></form>"}]] end
		local script = call_arguments.body.fields.script
		if script:find("form_number", 1, true) then
			is_submitted = true
			if is_canceled_after_submission then schedule(function() running_submission.cancel() end) end
			return [[{"value":""}]]
		end
		if script:find("responseStatus", 1, true) then return [[{"value":"200"}]] end
		return [[{"value":"complete 1 http://made-up.invalid/form"}]]
	end
	local connection = { service_description = { name = "made up", description = "", operations = {}, named_types = {}, gaps = {} }, call = function(operation_name, call_arguments, handlers)
		local is_stopped = false
		if is_submitted then submitted_page_calls = submitted_page_calls + 1 end
		local is_gone = submitted_page_calls > submitted_page_call_limit
		schedule(function()
			if is_stopped then return handlers.on_ended({ discriminator = "stopped", was_sent = true }) end
			if is_gone then return handlers.on_ended({ discriminator = "not now", error_message = "the browser is gone" }) end
			handlers.on_ended({ discriminator = "answer", value = json.parse(answer_call(operation_name, call_arguments)), deviations = {} })
		end)
		return { cancel = function() is_stopped = true end }
	end }
	local loader = webdriver_page_loader.create_page_loader({ event_loop = { now_ms = function() return now_ms end, schedule = schedule }, connection = connection, parse_html = reader(), capabilities = json.parse("{}"), stable_ms = 10 })
	local function wait_for_result(start)
		local result
		running_submission = start(function(ended) result = ended end)
		while not result do
			local next_index = 1
			for i, one in ipairs(scheduled) do if one.time_ms < scheduled[next_index].time_ms then next_index = i end end
			local next_call = assert(table.remove(scheduled, next_index), "the operation has no result")
			now_ms = math.max(now_ms, next_call.time_ms)
			next_call.handler()
		end
		return result
	end
	local loaded = wait_for_result(function(told) return loader.load_page("http://made-up.invalid/form", told) end)
	assert(loaded.discriminator == "done", "the page with the form can't be loaded")
	return wait_for_result(function(told) return loaded.value.forms[1].submit({}, told) end).discriminator
end

function tests.a_form_that_may_have_been_submitted_is_not_reported_as_safe_to_submit_again()
	eq(submit_form_in_failing_browser(math.huge, false), "done")
	for call_limit = 0, 3 do eq(submit_form_in_failing_browser(call_limit, false), "unclear", "gone after " .. call_limit .. " calls") end
	eq(submit_form_in_failing_browser(math.huge, true), "unclear", "canceled")
end

return tests
