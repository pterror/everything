-- The window with the link that lets a device in: the picture to scan, and what there is to see and to do.
local handed = require("pdog_tests.handed")
local connecting = require("web.device_connection_view")
local event_stream = require("web.event_stream")
local hash = require("web.hash")
local images = require("text.glyphs")
local keeping = require("ui.persistent_state")
local layouts = require("text.layout")
local lines = require("web.shared_object_server")
local looks = require("ui.style_sheets")
local memory = require("bind.memory")
local persons = require("ui.user_preferences")
local pixel_images = require("draw.pixel_image")
local qr = require("web.qr_code")
local servers = require("web.server")
local shown = require("ui.window_renderer")
local things = require("ui.page_description")
local trials = require("ui.test_window")

local support = ... or error("lua/pdog_tests/run.lua runs this", 0)
--: is(support, handed.Support)

local eq = require("pdog_tests.assert_values_are_identical")

local T = {}

-- Written by zxing-cpp 3.1.1 (ZXing_CreateBarcodeFromText, ecLevel=L) for the first so many bytes of TEXT: how many cells wide, and
-- the SHA-256 of all cells as "0" and "1". One for each version from 2 to 11, where it takes the same of the eight masks; which
-- one is free. It also read ours, of every length up to 321 bytes, and with ten cells wrong.
local TEXT = "https://songs.example-tailnet.ts.net:8443/#" .. ("7f3a9c5e1b2d4068"):rep(20)
--: Written = { bytes = Number, size = Number, hash = String }
local WRITTEN = {
	{ bytes = 19, size = 25, hash = "fb958ade39320230b1c93e76d5e0f6f06186e063c4473df311bc695d393d1582" },
	{ bytes = 33, size = 29, hash = "935d1e0741d401a0aa69db0c3611986f946a95554f8e233961094a187a5cd43c" },
	{ bytes = 55, size = 33, hash = "826f687412e229b5c304e30c5fcd8be5ddc133781d530e514912607c2f8c7b7c" },
	{ bytes = 79, size = 37, hash = "a51337cc11773357c5c31f402d2c607f4e6a991c4b685d1c7e63dcd324c2995c" },
	{ bytes = 109, size = 41, hash = "9978efcecc0c510dc20a261fa362ce0d570e8a725f1ab3a53bc91a1401c81948" },
	{ bytes = 135, size = 45, hash = "ba53f8411fabe5dd7f330e5fb82e5d90afa68c2af2b4c94e5a9a4f0721505cc7" },
	{ bytes = 157, size = 49, hash = "84fbf0a376829c8a0b19820c0bc752643e7aa8a1bf7a00c58a4481e3d3863eb3" },
	{ bytes = 193, size = 53, hash = "3a764148b6edadfdf4f2699ea145029b9a6bd032a72a43da88a5287fcd433223" },
	{ bytes = 231, size = 57, hash = "c6a37576ab64c95177f25f2ce87f20a3a78a355c6efaba78019a3b39322453c0" },
	{ bytes = 272, size = 61, hash = "7486c58d30e8587d6ab97f7904228d9198774c4a577c9930e6b88389b66aac5b" },
}
--: is(WRITTEN, List(Written))
function T.codes_are_those_that_another_program_writes()
	for _, one in ipairs(WRITTEN) do
		local code = qr.encode(TEXT:sub(1, one.bytes))
		eq(code.size, one.size) eq(#code.modules, code.size * code.size)
		eq(hash.hex_from_bytes(hash.sha256(table.concat(code.modules))), one.hash, one.bytes .. " bytes")
	end
	eq(qr.encode(TEXT:sub(1, 321)).size, 61)
	local ok, why = pcall(function()
		qr.encode(TEXT:sub(1, 322))
	end)
	eq(ok, false) eq(why, "too long for a QR code: 322 bytes")
end

local FIREFOX = "Mozilla/5.0 (Android 16; Mobile; rv:160.0) Gecko/160.0 Firefox/160.0"
-- time: unix_time's
--: Started = { trial = trials.TestWindow, handing = servers.HostedSite, copied = List(String), picture = Function({}, { Optional(pixel_images.PixelImage) }), time = trials.TestClock }
-- A listener that nobody connects to.
local Listener = {}
Listener.__index = Listener
function Listener.new(port) return setmetatable({ port = port }, Listener) end
function Listener:close() end
--: extends(Listener, servers.Listener)

local function start(origin)
	--: is(origin, Optional(String))
	--: returns(Started)
	local clock, time, copied, count = { now_ms = 0 }, { now_ms = 1766600000 }, {}, 0
	--: is(clock, trials.TestClock); is(time, trials.TestClock)
	--: is(copied, List(String))
	local function now_ms() return clock.now_ms end
	local function unix_time() return time.now_ms end
	local function nothing() end
	local server = servers.new({ listen = function(port) return Listener.new(port), nil end, schedule = nothing, memory = support.memory,
		now_ms = now_ms, now_unix_seconds = unix_time, log = function(message) error(message, 0) end, random_bytes = function(bytes)
			count = count + 1
			return (string.char(count % 256)):rep(bytes)
		end })
	local none = {}
	--: is(none, lines.SharedObjects)
	local handing = server:host_site({ file_byte_range_codec = require("files.file_codec").Range(require("web.codec").DATA_ONLY_ENDPOINT), file_json_codec = require("files.file_codec").File(require("web.codec").DATA_ONLY_ENDPOINT), site_name = "songs", port = 8443, get_base_urls = function() return { origin or "https://songs.example" } end,
		get_content = function() return nil end, create_shared_objects = function() return none end, page_build_id = "1" }) or error("nothing is handed out", 0)
	local kept, person = keeping.new(nil), persons.new(support.style(16).fonts, 1, false)
	local view = connecting.new({ hosted_site = handing, access_description = "Whoever is connected can see and change your songs.", copy_to_clipboard = function(text) copied[#copied + 1] = text end,
		timers = kept:get_timer_queue(), memory = support.memory })
	local look = looks.create_style_sheet({ page = { layout = { discriminator = "down", gap_rem = 0.5 } }, scan = { layout = { discriminator = "down", gap_rem = 0.5 } }, device = { layout = { discriminator = "across", gap_rem = 0.5 } } })
	local function page()
		local group = { discriminator = "group", key = "all", children = view:create_elements(look) }
		--: is(group, things.GroupElement)
		local all = { title = "Connect a device", style_sheet = look, header_elements = {}, main_element = group }
		--: is(all, things.Page)
		return all
	end
	local function picture() return view:find_image("code") end
	local trial = trials.new({ user_preferences = person, glyphs = support.glyphs(), memory = support.memory, pixel_row_blender = support.pixel_row_blender, ui_state = kept, width = 640, height = 900, clock = clock,
		create_root_element = shown.new({ user_preferences = person, ui_state = kept, get_page = page, find_picture = function(name) return view:find_image(name) end }) })
	return { trial = trial, handing = handing, copied = copied, picture = picture, time = time }
end

local function word_of(link)
	--: is(link, String)
	--: returns(String)
	return link:match("#(%x+)$") or ""
end

function T.a_link_is_there_until_it_was_used_or_is_too_old()
	local one = start()
	local t, handing, copied = one.trial, one.handing, one.copied
	t:get_node("heading", "No devices connected") t:get_node("img", "QR code of the link")
	t:press_element("button", "Copy link") t:get_node("button", "Copied")
	local first, picture = copied[1] or "", one.picture()
	assert((first:find("^https://songs%.example/#%x+$")))
	-- A press takes a second.
	eq(handing:find_remaining_link_ms(first), 299000)
	-- Too old: another one, and another picture.
	t:advance_time(298999) t:get_node("button", "Copied") eq(one.picture(), picture)
	t:advance_time(1) eq(t:find_node("button", "Copied"), nil) eq(handing:find_remaining_link_ms(first), nil) eq(one.picture() ~= picture, true)
	t:press_element("button", "Copy link")
	local second = copied[2] or ""
	eq(second ~= first, true)
	-- Used: it is gone at once, and the device is there.
	eq(handing.device_registry:register_device(word_of(first), FIREFOX), nil)
	assert((handing.device_registry:register_device(word_of(second), FIREFOX))) t:process_pending_changes()
	t:get_node("heading", "1 device") t:get_node("button", "Disconnect Firefox on Android") t:press_element("button", "Copy link")
	eq(copied[3] ~= second, true) eq(handing:find_remaining_link_ms(second), nil) eq(handing:find_remaining_link_ms(copied[3] or ""), 299000)
	-- The timer of the one that was used changes nothing for its successor.
	t:advance_time(200000) eq(handing:find_remaining_link_ms(copied[3] or ""), 99000) t:get_node("button", "Copied")
end

-- A picture to scan would lead a phone to itself.
function T.a_link_for_this_computer_only_says_so()
	for link, is in pairs({ ["http://localhost:80/#a"] = true, ["https://songs.localhost/#a"] = true, ["http://127.0.0.1:80/#a"] = true, ["http://127.1.2.3/#a"] = true,
		["http://[::1]:80/#a"] = true, ["https://machine.example.ts.net/#a"] = false, ["http://localhost.example/#a"] = false, ["http://127.0.0.1.example/#a"] = false,
		["http://192.168.1.5:80/#a"] = false, ["http://[fd7a::1]:80/#a"] = false }) do
		eq(connecting.is_loopback_link(link), is, link)
	end
	local one = start("http://localhost:8443")
	local t = one.trial
	eq(t:find_node("img", "QR code of the link"), nil) eq(one.picture(), nil)
	t:press_element("button", "Copy link")
	assert(((one.copied[1] or ""):find("^http://localhost:8443/#%x+$")))
	-- The next one, too.
	t:advance_time(300000) t:get_node("button", "Copy link") eq(t:find_node("img", "QR code of the link"), nil) eq(one.picture(), nil)
end

local function says(t, id)
	--: is(t, trials.TestWindow)
	--: is(id, String)
	--: returns(String)
	for path, node in pairs(t.ui.tree_state.nodes_by_path) do
		local el = node.element
		if path:find(id .. "/about", 1, true) and el.discriminator == "text" then return el.text end
	end
	return ""
end

function T.who_is_connected_can_be_ended()
	local one = start()
	local t, handing = one.trial, one.handing
	for _, name in ipairs({ FIREFOX, "curl" }) do
		handing.device_registry:register_device(word_of(handing:create_invitation_link()), name)
	end
	t:process_pending_changes() t:get_node("heading", "2 devices") t:get_node("group", "Unknown browser")
	local device = handing.device_registry:list_devices()[1] or error("nobody", 0)
	eq(says(t, device.id), "Connected just now")
	t:process_pending_changes() one.time.now_ms = one.time.now_ms + 60 t:advance_time(60000) eq(says(t, device.id), "Connected 1 minute ago")
	-- Its page opens and closes.
	local ended = {}
	--: is(ended, List(Number))
	local wire = { read_message = function() return nil end, send = function() end, get_unsent_byte_count = function() return 0 end, close = function(code) ended[#ended + 1] = code end }
	--: is(wire, event_stream.WebSocketConnection)
	local page = handing.shared_object_server:connect(device.id, wire) t:process_pending_changes() eq(says(t, device.id), "Connected 1 minute ago, open now")
	page:on_connection_closed() t:process_pending_changes() eq(says(t, device.id), "Connected 1 minute ago")
	handing.shared_object_server:connect(device.id, wire) t:process_pending_changes()
	t:press_element("button", "Disconnect Firefox on Android")
	eq(ended[1], 4001) eq(#handing.device_registry:list_devices(), 1) t:get_node("heading", "1 device") eq(t:find_node("button", "Disconnect Firefox on Android"), nil)
	t:press_element("button", "Disconnect Unknown browser") t:get_node("heading", "No devices connected")
end

return T
