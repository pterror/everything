-- pdog.viewers.sound_pack: the texts of its page, and playing by click and key, with a folder and a decoder in memory.
local keeping = require("ui.persistent_state")
local results = require("results")
local sound_pack = require("pdog.viewers.sound_pack")
local codec = require("web.codec")
local disk_addresses = require("pdog_tests.data_only_disk_addresses")
local support = ...
local eq = support.eq

local T = {}

local FOLDER, OPERATION = "/home/list/pack", { cancel = function() end }
local CONFIG = [=[{"config_version":2,"name":"Clicks","author":"Me","definition_method":"single","audio_file":"a.wav","options":{"random_pitch":true},"definitions":{"KeyA":{"timing":[[0,10],[10,20]]},"KeyQQ":{"timing":[[0,1]]}}}]=]

-- Opens a folder with these files. Returns the view, or nil if it isn't shown as a sound pack, and what happened: played: the number of sounds
local function open(files, output_error_message)
	local events = { played = 0 }
	local output = { error_message = output_error_message, set_kept_ready = function() end, play = function()
		events.played = events.played + 1
		return { has_ended = false, stop = function() end }
	end }
	local function floats(count) return { size = function() return count end, get = function() return 0 end, set = function() end, copy = function() end, subarray = function() end } end
	local viewers = sound_pack.new(disk_addresses, { file_byte_range_codec = require("files.file_codec").Range(require("web.codec").DATA_ONLY_ENDPOINT), sound_output = output, generate_random_bytes = function(count) return ("\0"):rep(count) end, decode_pack_icon = function(_, _, callback) callback(nil) end, default_folder_viewer = {},
		pack_sound_decoder = { allocate_floats = floats, open_sound_file = function(source, callback)
			if source.bytes ~= "sound" then return callback(nil, "not an audio file") end
			callback({ sound_tracks = { { samples_per_second = 1000, channels = 1, duration_seconds = 1, is_duration_measured = true } }, close = function() end, read_samples = function(_, _, _, count, callback_samples) callback_samples(floats(count)) end })
		end } })
	local reach = { create_sibling_address = function(_, name) return FOLDER .. "/" .. name end, create_read_result_address = function(_, _, given) return FOLDER .. "/" .. tostring(given) end,
		find_resource = function(address, callback)
			local name = address:match("([^/]*)$")
			local content = files[name]
			if not content then callback(results.failed("not found")) return OPERATION end
			callback(results.success({ type_name = "files.file.File", value = { discriminator = "object", fields = { at = address, size_bytes = #content } } }))
			return OPERATION
		end, call = function(address, _, _, callback)
			callback(results.success({ value = files[address:match("([^/]*)$")] }))
			return OPERATION
		end }
	local document = { ink = 0xFF000000, pale = 0xFF000000, accent = 0xFF000000, raised = 0xFF000000, line = 0xFF000000, sheet = {} }
	local context = { resource_client = reach, types = { ["files.file.File"] = { discriminator = "record", fields = {} } }, kept = keeping.new(), resource = { name = "pack", address = FOLDER }, viewed_part = { address = FOLDER },
		timers = { schedule_after = function() return {} end, cancel_timer = function() end }, get_theme = function() return { document = document } end, run = function() end }
	local view
	viewers.pack_folder_viewer.open(context, function(opened) view = opened end)
	return view, events
end

local function page_texts(view)
	local texts = {}
	local function visit(element)
		if element.text and element.text ~= "" then texts[#texts + 1] = element.text end
		for _, child in ipairs(element.children or {}) do visit(child) end
	end
	local page = view.page()
	for _, element in ipairs(page.header_elements) do visit(element) end
	return table.concat(texts, "\n"), page
end

function T.shows_the_pack_and_its_errors()
	local texts, page = page_texts(open({ ["config.json"] = CONFIG, ["a.wav"] = "sound" }))
	eq(texts, "Clicks\nBy Me\nMechvibes sound pack, format 2\nPress or click a key to play its sound.\nKeyQQ: unknown key name.\nRandom pitch isn't supported.\nShow files")
	eq(page.main_element.marks[1].key, "Escape")
end

function T.shows_decoding_and_output_errors()
	local texts = page_texts(open({ ["config.json"] = [=[{"sound":"b.wav","defines":{"30":[0,10]}}]=] }, "no device"))
	eq(texts, "pack\nMechvibes sound pack, format 1\nPress or click a key to play its sound.\nNo sound output: no device.\nThe pack has no name, which Mechvibes requires.\n“b.wav”: file not found.\nShow files")
end

function T.shows_why_a_pack_cannot_be_opened()
	eq((page_texts(open({ ["config.json"] = [=[{"config_version":3,"definitions":{},"definition_method":"single"}]=] }))), "pack\nCan't open sound pack: unsupported format 3 (supported: 1 and 2).\nShow files")
end

function T.does_not_open_other_folders()
	eq((open({})), nil)
	eq((open({ ["config.json"] = "{}" })), nil)
end

function T.plays_on_press_and_on_release()
	local view, events = open({ ["config.json"] = CONFIG, ["a.wav"] = "sound" })
	view.key_moved(30, true) eq(events.played, 1)
	view.key_moved(30, false) eq(events.played, 2)
	view.key_moved(31, true) eq(events.played, 2)
	local page = view.page()
	local bounds
	for _, mark in ipairs(page.main_element.marks) do if mark.key == "KeyA" then bounds = mark end end
	page.main_element.plane_view.tool.on_pointer_down({ x = bounds.x + 1, y = bounds.y + 1 }) eq(events.played, 3)
	page.main_element.plane_view.tool.on_pointer_up() eq(events.played, 4)
end

return T
