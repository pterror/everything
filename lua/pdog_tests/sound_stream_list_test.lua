-- lua/pdog/sound_stream_list.lua with a sound server and an event loop that only stand in.
local support = ...

local eq = support.eq

local T = {}

function T.a_changed_window_title_is_told_to_followers_without_a_change_of_the_sound_graph()
	local scheduled_handler, scheduled_time_ms = nil, nil
	local window_title = "First title"
	local program_endpoint = { key = "program 1", is_source = true, endpoint_type = "program", name = "Player", process_id = 7, is_active = true }
	local listing = require("pdog.sound_stream_list").listing({
		tools = { now_ms = function() return 1000 end, schedule = function(handler, time_ms) scheduled_handler, scheduled_time_ms = time_ms and handler or nil, time_ms end },
		graph = { read_graph = function(told)
			told({ discriminator = "done", value = { endpoints = { program_endpoint }, connections = {} } })
			return { cancel = function() end }
		end, subscribe_to_changes = function() return { cancel = function() end } end },
		windows = function(told) told({ { title = window_title, process_id = 7 } }) end,
		called = function() return nil end,
	})
	local changed_names = {}
	local follower_subscription = listing.subscribe_to_changes({ on_started = function() end, on_interrupted = function() end,
		on_event = function(changes) for _, row in ipairs(changes.changed_rows) do changed_names[#changed_names + 1] = row.name end end })
	listing.list(function() end)
	window_title = "Second title"
	eq(scheduled_time_ms > 1000, true)
	scheduled_handler()
	eq(table.concat(changed_names, ", "), "Second title")
	follower_subscription.cancel()
	eq(scheduled_handler, nil)
end

return T
