-- Two real browsers and the songs of one program, over the line (data/tests/shared.js), with both sides as lua/annotated_lua/page.lua makes them
-- from the type of lua/pdog_tests/page/things.lua.
local support = ...
local new_program = require("pdog_tests.page.shared")
-- What the module that lua/annotated_lua/page.lua writes asks for.
local HANDED = { ["page.things"] = require("pdog_tests.page.things"), ["web.json"] = require("web.json"), ["web.shared_object_server"] = require("web.shared_object_server"), ["web.json_validation"] = require("web.json_validation") }

local T = {}

local PAGE = [[<!DOCTYPE html>
<html lang="en"><meta charset="utf-8"><title>Songs</title><p></p><script type="module" src="shared_program.js"></script></html>
]]
-- What it takes is much less (seconds).
local LONGEST = 60

local function check(kind)
	local bun, browser = support.find_bun_and_browser_programs(kind)
	local log, directory = {}, support.directory()
	local sys = support.create_linux_computer_without_window(function(message) log[#log + 1] = message end)
	local handing
	local ok, why = pcall(function()
		local built, said = support.run(LONGEST, support.root .. "/bin/pdog", "start=annotated_lua.run", "page.lua", directory.path .. "/page", "handed=lua/pdog_tests/page/things.lua:Handed")
		if not built then error(said, 0) end
		directory.write("page/shared_program.js", support.read(support.root .. "/data/tests/page/shared_program.js"))
		local program, made = new_program(sys.now_ms), assert(support.compile("local require = ... " .. directory.read("handed.lua"), "@handed.lua"))(function(name) return HANDED[name] end)
		local port, stamp, saved, devices, kept = 0, directory.read("stamp"):match("%x+"), nil, {}, nil
		local function start(of)
			kept = require("pdog_tests.noted").new(saved)
			handing = assert(sys.web_server:host_site({ file_byte_range_codec = require("files.file_codec").Range(require("web.codec").DATA_ONLY_ENDPOINT), file_json_codec = require("files.file_codec").File(require("web.codec").DATA_ONLY_ENDPOINT), site_name = "songs", port = port, create_shared_objects = function() return made({ songs = program.songs }) end, page_build_id = of or stamp, page_state_store = kept.records, saved_devices = devices,
				save_devices = function(list) devices = list end,
				get_base_urls = function(at) return { "http://songs.localhost:" .. at } end, get_content = function(path)
					if path == "/" then return { media_type = "text/html; charset=utf-8", body = PAGE } end
					local there, text = pcall(directory.read, "page" .. path)
					return there and { media_type = "text/javascript; charset=utf-8", body = text } or nil
				end }))
			port = handing.port
		end
		local function stop(loses)
			saved = not loses and kept.out() or nil
			handing:stop()
			handing = nil
		end
		start()
		directory.write("link", handing:create_invitation_link())
		directory.write("link2", handing:create_invitation_link())
		local does = {
			own = function() program.own("c", "by itself") end,
			stop = stop, ["stop and lose"] = function() stop(true) end, start = start,
			["other stamp"] = function() stop() start("another") end, ["same stamp"] = function() stop() start() end,
			["end"] = function() for _, device in ipairs(handing.device_registry:list_devices()) do handing:remove_device(device.id) end end,
		}
		support.run(LONGEST, "sh", "-c", 'timeout -k 5 "$0" "$@" > /dev/null 2> "$5/errors" &', tostring(LONGEST), bun, support.root .. "/data/tests/shared.js",
			kind, browser, directory.path)
		local done, last = 0, sys.now_ms() + (LONGEST + 6) * 1000
		local function has(name) return (pcall(directory.read, name)) end
		while not has("out") and sys.now_ms() < last do
			sys.wait_for_events(20)
			program.turn()
			if has("ask") then
				local number, what = directory.read("ask"):match("^(%d+) (.*)$")
				if tonumber(number) > done then
					done = tonumber(number)
					does[what]()
					directory.write("did", number)
				end
			end
		end
		if not has("out") then error(kind .. " didn't get through: " .. directory.read("errors"), 0) end
		local wrong = directory.read("out")
		if wrong ~= "" then error(wrong, 0) end
		support.eq(table.concat(log, "\n"):gsub("/home/secret is full", ""):gsub("a change failed: [^\n]*", ""), "", "what the program logged")
	end)
	if handing then handing:stop() end
	directory.remove()
	if not ok then error(why, 0) end
end

function T.two_browsers_share_the_songs_in_chromium() check("chromium") end
function T.two_browsers_share_the_songs_in_firefox() check("firefox") end

return T
