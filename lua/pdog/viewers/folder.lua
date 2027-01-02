-- Shows a folder as its items with previews, not as a table of names. The view is pdog.list_view's; this lists the folder for it, again whenever it changes.
--
--   folder({ blank, draw_table, search, values }, voices, stage, repositories, more) -> a Way: as pdog.list_view has them. voices: what plays an audio file in the folder (pdog.inline_playback); nil: nothing does.
--     stage: pdog.exclusive_playback's, the same for all that play
--     repositories: what says of a folder how it stands in its repository (pdog.repository_signs' Following); nil: nothing does. It's asked once the folder's list
--       is shown, and again whenever the folder is listed again
--     more: parts of the list besides the folder's own (pdog.list_sorting's More), such as the properties that people set; nil: none
local arranging = require("pdog.list_sorting")
local list_view = require("pdog.list_view")
local listed = require("pdog.folder_snapshot")
local measuring = require("pdog.folder_size_measurement")
local one_playing = require("pdog.exclusive_playback")
local results = require("results")
local space_use = require("disks.disk_usage")
local paced = require("pdog.rate_limiter")
local playing_here = require("pdog.inline_playback")
local repository_signs = require("pdog.repository_signs")
local thing = require("pdog.resource")
local way = require("pdog.viewer")

--: extends(repository_signs.Sign, list_view.RowSign)

return function(o, voices, stage, repositories, more)
	--: is(o, list_view.Options); is(voices, Optional(playing_here.Voices)); is(stage, one_playing.Stage); is(repositories, Optional(repository_signs.Following)); is(more, Optional(arranging.More))
	local function open(around, told)
		--: is(around, way.ViewerContext)
		--: is(told, Function({ Optional(way.View) }, {}))
		--: returns()
		local reach, types, folder_at = around.resource_client, around.types, around.viewed_part.address
		local all_now, token, is_told = listed.snapshot_from_items({}), 0, false --: is(all_now, listed.Listed); is(token, Number)
		local look_again, ask_again = nil, nil
		--: is(ask_again, Optional(Function({}, {})))
		--: is(look_again, Optional(Function({ Optional(Function({}, {})) }, {})))
		local list_folder = around.list or function(at, _, done) listed.list(reach, types, at, done) end
		--: is_function(list_folder, { String, Optional(listed.Listed), Function({ Optional(listed.Listed), String }, {}), Optional(Boolean) }, {})
		local hearers = {} --: is(hearers, List(Function({ Optional(String) }, {})))
		local sample = around.sample
		local kind = more and more.kind(arranging.FOLDER) or arranging.FOLDER
		local told_more = function(_) end --: is_function(told_more, { String }, {})
		local more_here = more and more.open(kind, function(key) return all_now.thing(key) end, function(key) told_more(key) end) or nil
		-- The mark that each thing had when the folder was listed last: with another one it may have others of what `more` knows.
		local marks = {} --: is(marks, Map(String, String))
		local playing = nil --: is(playing, Optional(playing_here.Playing))
		local function at_of(key)
			--: is(key, String)
			--: returns(String)
			local at = folder_at
			for name in key:gmatch("[^/]+") do at = thing.in_folder(reach, at, name) end
			return at
		end
		local tools = { now_ms = around.now_ms, schedule = function(run) around.timers:schedule_after(0, run) end } --: is(tools, results.EventLoop)
		local told_measured = function() end --: is_function(told_measured, {}, {})
		-- On a disk of this computer its process measures; anything else is measured through its lists, with what is hidden.
		local space = measuring.new({ listing_of = function(key)
			local measure = around.measure
			local here = measure and measure(at_of(key))
			if here then return here end
			return space_use.create_disk_usage_listing(function(hear)
				return space_use.measure_disk_usage(tools, space_use.DEFAULT_MIN_SHARE, space_use.DEFAULT_MAX_DEPTH, function(inner, told)
					listed.list(reach, types, at_of(key == "" and inner or inner == "" and key or key .. "/" .. inner), function(all)
						if not all then return told(nil) end
						local out = {} --: is(out, List(space_use.ListedItem))
						for i, name in ipairs(all.names) do out[i] = { name = name, is_folder = all.is_folder(i), size_bytes = all.size(i) or 0 } end
						told(out)
					end, true)
				end, hear)
			end)
		end, changed = function() told_measured() end, written = around.written })
		-- below: the last folder in this one that was listed for a thing in it.
		local below = nil --: is(below, Optional({ key = String, all = listed.Listed }))
		local function find(key, got)
			--: is(key, String); is(got, Function({ Optional(thing.Resource) }, {}))
			--: returns()
			local parent, name = key:match("^(.*)/([^/]+)$")
			if not parent or not name then return got(all_now.thing(key)) end
			local known = below
			if known and known.key == parent then return got(known.all.thing(name)) end
			list_folder(at_of(parent), nil, function(all)
				if all then below = { key = parent, all = all } end
				got(all and all.thing(name) or nil)
			end)
		end
		local signs = nil --: is(signs, Optional(repository_signs.Signs))
		local shown = list_view.new(o, around, { measured = space, find = find, sign = repositories and function(key)
			local status = signs and signs.status(key)
			return status and repository_signs.sign(status) or nil
		end or nil, control = voices and function(key) return playing and playing.control(key) end or nil, is_next_or_previous_target = voices and playing_here.is_sound or nil, progress = voices and function(key) return playing and playing.progress(key) end or nil, kind = kind, at_of = function(key) return thing.in_folder(reach, folder_at, key) end,
			sample = sample and function(names) return sample(names, all_now, folder_at) end or nil, reload = function(done)
				space.again()
				hearers[#hearers + 1] = done
				if look_again then look_again() end
			end, ask = function() if ask_again then ask_again() end end })

		local steps_in, own_things = around.steps_in, shown.view.things
		if steps_in and own_things then own_things.steps = function() return steps_in(folder_at, shown.how()) end end

		-- The audio file that plays here belongs to the view: it goes on while the person does something else in the folder, and ends with the view.
		if voices then
			local view = shown.view
			local things, own_actions, own_label, own_close = view.things, view.actions, view.label, view.close
			local player = playing_here.new(around, voices, { thing = function(key) return all_now.thing(key) end, order = function() return shown.order end, redraw = shown.redraw, chosen = function()
				local keys = {} --: is(keys, List(String))
				for i, one in ipairs(things and things.list_selected_resources() or {}) do keys[i] = one.name end
				return keys
			end }, stage)
			playing = player
			shown.follow_list_order_changes(player.on_list_order_changed)
			view.toolbars = player.toolbars
			view.actions = function()
				local out = own_actions()
				for _, one in ipairs(player.actions()) do out[#out + 1] = one end
				return out
			end
			view.label = function(id) return player.label(id) or own_label and own_label(id) end
			view.closing_would_stop_playback_or_program = player.is_inline_media_playing
			view.close = function(done)
				player.close()
				own_close(done)
			end
		end

		if more and more_here then
			local view = shown.view
			local own_label, own_close = view.label, view.close
			view.label = function(id) return more.label(id) or own_label and own_label(id) end
			view.close = function(done)
				more_here.close()
				own_close(done)
			end
		end
		if repositories then
			local view = shown.view
			local own_notes, own_close = view.notes, view.close
			signs = repositories.follow(folder_at, function(keys, is_all)
				if shown.is_closed() or not is_told then return end
				shown.changed(is_all and all_now.names or keys)
			end)
			view.notes = function()
				local text, stays = nil, false --: is(text, Optional(String)); is(stays, Boolean)
				if own_notes then
					local told, is_kept = own_notes()
					text, stays = told, is_kept == true
				end
				local says = repository_signs.describe_branch_status(signs and signs.place())
				if text and says then return says .. " · " .. text, stays end
				return text or says, text ~= nil and stays
			end
			view.close = function(done)
				if signs then signs.stop() end
				own_close(done)
			end
		end

		-- Rows whose values were read since the view was last told, which is at most every 100 ms.
		local read_keys, is_telling, values = {}, false, o.values --: is(read_keys, List(String))
		local function came(key)
			--: is(key, String)
			--: returns()
			read_keys[#read_keys + 1] = key
			if is_telling then return end
			is_telling = true
			around.timers:schedule_after(100, function()
				local keys = read_keys
				read_keys, is_telling = {}, false
				if not shown.is_closed() then shown.changed(keys) end
			end)
		end
		told_more = came
		local function read_of(now)
			--: is(now, listed.Listed)
			--: returns(Optional(arranging.Read))
			if not values then return nil end
			local read = { known = function(key)
				local i = now.index[key]
				return i and values.find_cached_properties(folder_at, key, now.mark(i)) or nil
			end, want = function(key, is_first)
				local i = now.index[key]
				if i then values.request_properties(folder_at, key, now.mark(i), function() came(key) end, is_first) end
			end, stop = values.cancel_queued_reads } --: is(read, arranging.Read)
			return read
		end

		-- What was last said of each thing's bytes with its contents; the view is told those that are different, at most every 100 ms.
		local said_bytes, is_saying = {}, false --: is(said_bytes, Map(String, Number))
		told_measured = function()
			if is_saying then return end
			is_saying = true
			around.timers:schedule_after(100, function()
				is_saying = false
				if shown.is_closed() then return end
				local keys = {} --: is(keys, List(String))
				for _, name in ipairs(all_now.names) do
					local use = space.use(name)
					local bytes = use and use.contained_bytes or -1
					if bytes ~= (said_bytes[name] or -1) then keys[#keys + 1], said_bytes[name] = name, bytes end
				end
				shown.changed(keys)
			end)
		end

		look_again = function(done)
			token = token + 1
			local mine = token
			list_folder(folder_at, all_now, function(all, why)
				if shown.is_closed() or mine ~= token then
					if done then done() end
					return
				end
				local trouble = not all and why or nil
				local now = all or listed.snapshot_from_items({})
				all_now = now
				local supply = measuring.supply(arranging.supply(now, read_of(now)), space, around.written)
				local signs_now = signs
				if signs_now then supply = repository_signs.supply(supply, signs_now) end
				if more_here then
					local others, new = {}, {} --: is(others, List(String)); is(new, Map(String, String))
					for i, name in ipairs(now.names) do
						local mark = now.mark(i)
						if marks[name] and marks[name] ~= mark then others[#others + 1] = name end
						new[name] = mark
					end
					marks = new
					more_here.again(others)
					supply = more_here.supply(supply)
				end
				shown.came({ supply = supply, thing = now.thing }, trouble)
				if done then done() end
				local heard = hearers
				hearers = {}
				for _, hear in ipairs(heard) do hear(trouble) end
				if not is_told then
					is_told = true
					shown.view.is_place = true
					told(shown.view)
				end
				-- After the list is handed on, so that no picture of the folder waits for its repository.
				if signs_now then signs_now.look() end
			end)
		end
		local pace = paced.new({ now_ms = around.now_ms, after = function(ms, run) around.timers:schedule_after(ms, run) end }, function(done) if look_again then look_again(done) end end)
		ask_again = pace.ask
		pace.ask()
		around.follow(folder_at, nil, pace.ask)
	end
	local own = { id = "folder", supported_type_name = "folders.folder.Folder", open = open } --: is(own, way.Viewer)
	return own
end
