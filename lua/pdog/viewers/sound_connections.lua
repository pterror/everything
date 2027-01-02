-- Shows what gives and takes sound and what is connected to what, and lets a person connect them: drag from a thing on one side onto a thing on the
-- other. pdog.sound_connections decides what is shown and where; this draws it and has the pointer.
--
--   sound_connections(o, of) -> a Way for a audio_io.connection_store.ConnectionStore, whose `graph` is the audio_io.sound_graph.SoundGraph that it shows. o: Options, below
--     of: nil, or what makes it the Way for a row of the list of these things (pdog.sound_rows) instead: id: of the Way. shows: the type of the rows.
--       at: the address of the ConnectionStore. thing_key(the row's address) -> the key of the row's thing, or nil if it isn't such an address.
--       Such a window shows the same view with the row's thing chosen, so that its path is what isn't dimmed; the thing is shown though it may be idle.
--       Opening the row of a thing that isn't there any more fails and says so
--
-- The pointer, as the plane's Hand (ui.zoomable_plane): a press chooses a tile or a line (the selection is a ui.choice, as a list's). A drag from a tile draws a line to the pointer and
--   connects on a tile of the other side. A drag from the end of a line moves that end: onto another tile of its side it's connected there instead, anywhere else it's
--   disconnected. What can take the dragged end has the state "target" meanwhile.
-- The keys, as the Hand's key: Up and Down go through the tiles of a column, or through the lines; Right and Left follow the sound: from a tile to its first line, or
--   to the nearest tile on that side if it has none, and from a line to the tile at that end. Enter on a tile begins connecting it: the arrows go through the tiles
--   that can take it, with the line that would be made drawn, Enter connects, Escape gives up. There is no ARIA pattern for this; it's a drag's two ends chosen one
--   after the other. What the keys are on has a ring (a tile) or a halo (a line), from the first key until the pointer is pressed.
-- What is chosen dims all that isn't on its path.
-- Remembered: a connection made here is remembered (ConnectionStore.remember_connection) and made again when both its ends are there. One that isn't connected now is a dashed line,
--   and an end that isn't there a pale tile; one that is connected has a dot at each end. "Forget this connection" ends it; Disconnect doesn't. An end moved onto
--   another tile is remembered there instead.
-- Undo: connecting, disconnecting, forgetting and moving an end are each a Step, which the window undoes and does again (way.Change). A step holds keys of things: after
--   a program started its audio again they're others, and the step says that it can't be undone.
-- How loud: the things that give and are shown are followed (SoundGraph.levels) while this is drawn, and not otherwise: each drawing notes its time, and a following
--   whose drawing is outstanding for UNSEEN_MS ends. What takes has no level of its own: it shows the loudest of what comes in.
-- Stripes in the color of the meters run along a line while sound flows, wider and faster the louder it is as it's heard (in dB); a silent line is thin and still.
--   A line that the session manager made is fainter than one that a person made.
local changes = require("object_store.change_tracking")
local controls = require("ui.control")
local icon_files = require("applications.icon_files")
local invoking = require("actions.action")
local display = require("draw.display_list")
local carried = require("web.codec")
local connection_store = require("audio_io.connection_store")
--: local sound_graphs = require("audio_io.sound_graph")
local json = require("web.json")
local json_list_filtering = require("web.json_list_filtering")
local lists = require("ui.list")
local looks = require("ui.style_sheets")
local other_windows = require("wayland.other_windows")
local pixel_images = require("draw.pixel_image")
local planes = require("ui.zoomable_plane")
local results = require("results")
local seens = require("pdog.theme")
local sound_connections = require("pdog.sound_connections")
local things = require("ui.page_description")
local values = require("web.json_validation")
local way = require("pdog.viewer")

--: local Json = json.Json
--: local Tile = sound_connections.Tile
--: local Line = sound_connections.Line
-- What the pointer holds since it was pressed. key: of the tile or line. is_from: of a line, whether its giver's end is held. x, y: where it was pressed; now_x, now_y: where it is,
-- in units of the plane. is_moved: it's a drag by now. over: the key of the tile that would take it. by_keys: it's being connected with the keys, and the pointer has no
-- part in it.
--: Held = {
--:   discriminator = OneOf("tile", "line"),
--:   key = String,
--:   is_from = Boolean,
--:   x = Number,
--:   y = Number,
--:   now_x = Number,
--:   now_y = Number,
--:   is_moved = Boolean,
--:   over = Optional(String),
--:   by_keys = Boolean,
--: }
-- icon(names, told): told(the picture of the program's icon), or told(nil) if it has none; names: as applications.icon_files has them.
-- windows(told): told(the windows of all programs), or told(nil) where the desktop doesn't say them.
-- called(names) -> what the program's desktop entry calls it, or nil if it has none.

-- The two ends of a connection, with what they were called when it was changed.
--: Ends = {
--:   from = String,
--:   to = String,
--:   from_name = String,
--:   to_name = String,
--: }
-- What a person did at once. cut: the connections that it ended. made: those that it made. forgotten: what isn't remembered any more because of it. remembered: what
-- is remembered because of it, known when it was first done.
--: Step = {
--:   text = String,
--:   cut = List(Ends),
--:   made = List(Ends),
--:   forgotten = List(connection_store.SavedConnection),
--:   remembered = List(connection_store.SavedConnection),
--: }
--: local codec = require("web.codec")
--: SoundConnectionJsonCodecs = {
--:   sound_graph_json_codec = codec.JsonCodec(sound_graphs.Graph),
--:   sound_endpoint_json_codec = codec.JsonCodec(sound_graphs.SoundEndpoint),
--:   sound_connection_json_codec = codec.JsonCodec(sound_graphs.Connection),
--:   peak_level_json_codec = codec.JsonCodec(sound_graphs.PeakLevel),
--:   matched_connection_json_codec = codec.JsonCodec(connection_store.MatchedConnection),
--:   measured_peak_levels_json_codec = codec.JsonCodec(sound_graphs.LevelsMeasured),
--:   endpoint_keys_json_codec = codec.JsonCodec(sound_graphs.EndpointKeys),
--:   connection_keys_json_codec = codec.JsonCodec(sound_graphs.ConnectionKeys),
--:   stored_connections_json_codec = codec.JsonCodec(connection_store.StoredConnections),
--:   saved_connection_json_codec = codec.JsonCodec(connection_store.SavedConnection),
--:   remembered_connection_json_codec = codec.JsonCodec(connection_store.RememberedConnection),
--: }
--: is_data_type(SoundConnectionJsonCodecs)
--: Options = {
--:   sound_connection_json_codecs = SoundConnectionJsonCodecs,
--:   icon = Function({ icon_files.Names, Function({ Optional(pixel_images.PixelImage) }, {}) }, {}),
--:   windows = Function({ Function({ Optional(List(other_windows.WindowIdentity)) }, {}) }, {}),
--:   called = Function({ icon_files.Names }, { Optional(String) }),
--: }
--: is_data_type(Options)
--: Of = {
--:   id = String,
--:   shows = String,
--:   at = String,
--:   thing_key = Function({ String }, { Optional(String) }),
--: }
--: is_data_type(Of)
--: Rules = {
--:   of = seens.Document,
--:   sheet = looks.StyleSheet,
--: }

-- Logical pixels: how far from a line a press still means it; what moves less is a click.
local NEAR, TINY = 7, 4
-- Of a line's length from its end, a press there holds that end.
local END = 0.2
-- Units of the plane: the picture of a thing in its tile, and around it; the bar that shows how loud it is; how wide a line is, and a stripe on it; how long a stripe and the room after it are.
local ICON, INSET, METER, THIN, STRIPE, ROOM = 32, 10, 3, 2, 14, 12
-- Units of the plane: how wide a stripe is on a line that is just heard, and on one at full level.
local NARROW, WIDE = 2.5, 9
-- Units a second that stripes move at when just heard, and what is added at full level.
local SLOW, FAST = 14, 150
-- dB: what a meter and a line show as nothing.
local SILENCE = -48
-- A level falls by this much a second, so that a short peak is seen.
local FALL = 1.6
-- What is quieter counts as silence: -48 dB.
local QUIET = 0.004
-- How long after a drawing it's drawn again while a meter falls (ms).
local METER_REDRAW_INTERVAL_MS = 1000
-- How long a drawing may be outstanding before nobody sees this, and how long after a drawing the next one is requested to find that out while only silence is told (ms).
local UNSEEN_MS, VISIBILITY_CHECK_INTERVAL_MS = 2500, 30000
local POINTS = 24

-- Units of the plane, from a tile's top: where what it says small begins.
local SMALL_AT = 25
-- Units of the plane: the picture of a program above its places.
local SMALL_ICON = 16
local TARGET, DIM, BUSY, ABSENT, KEYS = "target", "dim", "busy", "absent", "keys"
-- Units of the plane: how wide the band around the tile is that the keys are on.
local KEYS_BAND = 3
-- Units of the plane: how much wider than a line the halo is that says the keys are on it.
local HALO = 7
-- How much of a tile is seen whose thing isn't there, and of a line that is remembered and not connected.
local PALE = 0.45
-- Units of the plane: a dash of a line that isn't connected and the room after it; the dot at each end of a remembered line that is connected.
local DASH, DASH_ROOM, DOT = 6, 6, 9

local abs, floor, max, min, sqrt = math.abs, math.floor, math.max, math.min, math.sqrt

-- A level as it's heard, from 0 at SILENCE dB and below to 1 at 0 dB.
local function heard(level)
	--: is(level, Number)
	--: returns(Number)
	return level > 0 and max(0, min(1, 1 - math.log10(level) * 20 / SILENCE)) or 0
end

-- A color with its alpha multiplied.
local function thin(color, by)
	--: is(color, Number); is(by, Number)
	--: returns(Number)
	local alpha = floor(color / 0x1000000)
	return (color - alpha * 0x1000000) + floor(alpha * max(0, min(1, by)) + 0.5) * 0x1000000
end

-- The part of a line from `from` to `to` units along it, as points.
local function part(points, from, to)
	--: is(points, List(Number)); is(from, Number); is(to, Number)
	--: returns(List(Number))
	local out, at = {}, 0 --: is(out, List(Number))
	for i = 1, #points / 2 - 1 do
		local ax, ay, bx, by = points[2 * i - 1] or 0, points[2 * i] or 0, points[2 * i + 1] or 0, points[2 * i + 2] or 0
		local long = sqrt((bx - ax) ^ 2 + (by - ay) ^ 2)
		if long > 0 and at + long > from and at < to then
			local t0, t1 = max(0, (from - at) / long), min(1, (to - at) / long)
			if #out == 0 then out[1], out[2] = ax + (bx - ax) * t0, ay + (by - ay) * t0 end
			out[#out + 1], out[#out + 2] = ax + (bx - ax) * t1, ay + (by - ay) * t1
		end
		at = at + long
	end
	return out
end

-- value: what the graph's look gave. kept: what the keeper's look gave.
local function read_graph(json_codecs, value, kept)
	--: is(json_codecs, SoundConnectionJsonCodecs); is(value, Json); is(kept, Optional(Json))
	--: returns(sound_connections.Graph)
	local graph = { things = {}, lines = {}, remembered = {} } --: is(graph, sound_connections.Graph)
	local function is_sound_endpoint(item)
		--: is(item, Json)
		--: returns(Boolean)
		return (pcall(function() return json_codecs.sound_endpoint_json_codec.read(item) end))
	end
	local function is_sound_connection(item)
		--: is(item, Json)
		--: returns(Boolean)
		return (pcall(function() return json_codecs.sound_connection_json_codec.read(item) end))
	end
	local function is_matched_connection(item)
		--: is(item, Json)
		--: returns(Boolean)
		return (pcall(function() return json_codecs.matched_connection_json_codec.read(item) end))
	end
	local is_graph_read, sound_graph = pcall(function() return json_codecs.sound_graph_json_codec.read(json_list_filtering.remove_unreadable_list_items(value, { is_sound_endpoint, is_sound_connection })) end)
	if not is_graph_read then sound_graph = nil end
	if not sound_graph then return graph end
	for _, one in ipairs(sound_graph.endpoints) do
		graph.things[#graph.things + 1] = { key = one.key, gives = one.is_source, kind = one.endpoint_type, name = one.name, about = one.stream_description, icon_name = one.icon_name,
			process_number = one.process_id, application_id = one.app_id, program_file = one.executable_name, other_side = one.opposite_endpoint_key, is_busy = one.is_active }
	end
	for _, one in ipairs(sound_graph.connections) do graph.lines[#graph.lines + 1] = { from = one.source_key, to = one.destination_key, is_busy = one.is_active, made_by = one.created_by } end
	local is_store_read, stored = pcall(function() return json_codecs.stored_connections_json_codec.read(json_list_filtering.remove_unreadable_list_items(kept, { is_matched_connection })) end)
	if not is_store_read then stored = nil end
	for _, one in ipairs(stored and stored.connections or {}) do graph.remembered[#graph.remembered + 1] = { source = one.source, destination = one.destination, source_keys = one.source_keys, destination_keys = one.destination_keys } end
	return graph
end

return function(o, of)
	--: is(o, Options); is(of, Optional(Of))
	local function open(around, told)
		--: is(around, way.ViewerContext)
		--: is(told, Function({ Optional(way.View) }, {}))
		--: returns()
		local reach, at, kept, noted = around.resource_client, around.viewed_part.address, around.kept, changes.create_change_log()
		-- The key of the thing that is chosen once it's first shown, for a row.
		local first = nil --: is(first, Optional(String))
		if of then
			first = of.thing_key(around.get_address())
			if not first then return told(nil) end
			at = of.at
		end
		-- Where the keeper's graph is: the address of a thing's field (web.codec).
		local graph_at = at .. "/graph"
		local saved = around.saved_state
		local shows_everything = type(saved) == "table" and saved.discriminator == "object" and saved.fields.shows_everything == true
		local graph, trouble, is_closed, is_told = nil, nil, false, false --: is(graph, Optional(sound_connections.Graph)); is(trouble, Optional(String))
		local laid = sound_connections.layout_graph({ things = {}, lines = {}, kept = {} }, {}, {})
		local order = {} --: is(order, List(String))
		local places = {} --: is(places, Map(String, Number))
		local plane, choice = kept:get_plane_view("sounds"), kept:get_list_selection("sounds")
		local held = nil --: is(held, Optional(Held))
		-- Whether the keys were used since the pointer was last pressed: then it's shown what they are on.
		local uses_keys = false
		-- The keys of what was disconnected here: they stay shown while this is open, though no sound may go through them any more.
		local keeps = {} --: is(keeps, Set(String))
		if first then keeps[first] = true end
		-- peaks: as they were told last, by the key of what gives. levels: as they are drawn, falling. drawn_ms: when levels were made. seen_ms: when it was last drawn. drawing_requested_ms: since when a drawing for levels is outstanding.
		local peaks, levels, drawn_ms, seen_ms, drawing_requested_ms = {}, {}, nil, nil, nil --: is(drawing_requested_ms, Optional(Number)); is(peaks, Map(String, Number)); is(levels, Map(String, Number)); is(drawn_ms, Optional(Number)); is(seen_ms, Optional(Number))
		local followed, following_levels, is_redraw_scheduled, has_started_requesting_window_titles = "", nil, false, false --: is(following_levels, Optional(results.Operation))
		local rules = nil --: is(rules, Optional(Rules))
		-- flows: by the key of a line, how far its stripes have moved, in units of the plane. flowed_ms: when they last moved.
		local flows, flowed_ms = {}, nil --: is(flows, Map(String, Number)); is(flowed_ms, Optional(Number))
		-- windows: of all programs, as they were told last. icons: by what a thing says of itself; icons_asked: those that were asked for.
		local windows = {} --: is(windows, List(other_windows.WindowIdentity))
		local icons, icons_asked = {}, {} --: is(icons, Map(String, pixel_images.PixelImage)); is(icons_asked, Set(String))
		local request_missing_program_icons, request_window_titles_repeatedly = function() end, function() end

		local function changed()
			noted:record_change("")
		end
		local function name_of(key)
			--: is(key, String)
			--: returns(String)
			local tile = laid.by_key[laid.of_thing[key] or ""]
			if not tile then return key end
			return not tile.group and tile.thing.kind == "program" and tile.thing.name or sound_connections.full_title(laid, tile)
		end
		local function chosen_lines()
			--: returns(List(Line))
			local out = {} --: is(out, List(Line))
			for _, line in ipairs(laid.lines) do if choice:is_key_selected(line.key) then out[#out + 1] = line end end
			return out
		end

		local function stop_levels()
			local now = following_levels
			if now then now.cancel() end
			following_levels, followed, peaks = nil, "", {}
		end
		-- Ends the following instead if the drawing before is still outstanding, as nobody sees this then.
		local function request_drawing_of_levels()
			--: returns()
			local time = around.now_ms()
			local requested = drawing_requested_ms or time
			if time - requested > UNSEEN_MS then return stop_levels() end
			drawing_requested_ms = requested
			changed()
		end
		-- Follows how loud the givers that are shown are, if those are others than before.
		local function follow_levels()
			--: returns()
			local keys, names = {}, {} --: is(keys, List(String)); is(names, List(String))
			for _, tile in ipairs(laid.tiles) do
				for _, key in ipairs(tile.gives_key and (tile.column == 2 and { tile.gives_key } or tile.members) or {}) do
					if not sound_connections.is_absent(key) then keys[#keys + 1], names[#names + 1] = key, key end
				end
			end
			local sign = table.concat(names, "\n")
			if sign == followed and following_levels then return end
			stop_levels()
			if #keys == 0 then return end
			followed = sign
			local given = o.sound_connection_json_codecs.endpoint_keys_json_codec.write({ endpoint_keys = keys }, "")
			following_levels = reach.follow(reach.create_read_result_address(graph_at, "create_level_meter", given), "subscribe_to_levels", function(event)
				if is_closed or event.discriminator ~= "heard" or followed ~= sign then return end
				local function is_peak_level(item)
					--: is(item, Json)
					--: returns(Boolean)
					return (pcall(function() return o.sound_connection_json_codecs.peak_level_json_codec.read(item) end))
				end
				local is_read, measured = pcall(function() return o.sound_connection_json_codecs.measured_peak_levels_json_codec.read(json_list_filtering.remove_unreadable_list_items(json.parse_surrogateescape(event.value), { is_peak_level })) end)
				if not is_read then measured = nil end
				local do_levels_need_drawing = false
				for _, one in ipairs(measured and measured.levels or {}) do
					local audible_peak = one.peak < QUIET and 0 or min(1, one.peak)
					-- While a steady sound is heard, the stripes move.
					do_levels_need_drawing = do_levels_need_drawing or audible_peak > 0 or audible_peak ~= (peaks[one.endpoint_key] or 0)
					peaks[one.endpoint_key] = audible_peak
				end
				if do_levels_need_drawing or around.now_ms() - (seen_ms or 0) >= VISIBILITY_CHECK_INTERVAL_MS then request_drawing_of_levels() end
			end)
		end
		local function redraw_moving_meters()
			--: returns()
			is_redraw_scheduled = false
			if not is_closed then request_drawing_of_levels() end
		end
		-- Called when it's drawn: it's seen, so it follows; and it's drawn again while something moves.
		local function saw(moves)
			--: is(moves, Boolean)
			--: returns()
			seen_ms, drawing_requested_ms = around.now_ms(), nil
			follow_levels()
			request_missing_program_icons()
			if not has_started_requesting_window_titles then
				has_started_requesting_window_titles = true
				request_window_titles_repeatedly()
			end
			if not moves or is_redraw_scheduled then return end
			is_redraw_scheduled = true
			around.timers:schedule_after(METER_REDRAW_INTERVAL_MS, redraw_moving_meters)
		end
		-- How loud each tile is now: what it gives, falling; one that only takes shows the loudest of what comes in over busy lines.
		local function levels_now()
			--: returns(Map(String, Number), Boolean)
			local time = around.now_ms()
			local passed = (time - (drawn_ms or time)) / 1000
			drawn_ms = time
			local now, moves = {}, false --: is(now, Map(String, Number))
			for _, tile in ipairs(laid.tiles) do
				if tile.gives_key then
					local peak = 0
					for _, key in ipairs(tile.members) do peak = max(peak, peaks[key] or 0) end
					local level = max(peak, (levels[tile.key] or 0) - FALL * passed)
					if level < QUIET then level = 0 end
					now[tile.key], moves = level, moves or level > 0
				end
			end
			for _, line in ipairs(laid.lines) do
				local to = laid.by_key[line.to]
				if line.is_busy and to and not to.gives_key then now[line.to] = max(now[line.to] or 0, now[line.from] or 0) end
			end
			levels = now
			return now, moves
		end

		local function took(new)
			--: is(new, sound_connections.Graph)
			--: returns()
			graph, trouble = new, nil
			local before = {} --: is(before, Map(String, Number))
			for i, tile in ipairs(laid.tiles) do before[tile.key] = i end
			laid = sound_connections.layout_graph(sound_connections.filter_visible_graph(sound_connections.replace_program_names(sound_connections.with_absent(new), o.called), shows_everything, keeps), before, windows)
			order, places = {}, {}
			for _, tile in ipairs(laid.tiles) do order[#order + 1] = tile.key end
			for _, line in ipairs(laid.lines) do order[#order + 1] = line.key end
			for i, key in ipairs(order) do places[key] = i end
			changed()
		end
		-- Asks for the icons that weren't asked for yet.
		request_missing_program_icons = function()
			for _, tile in ipairs(laid.tiles) do
				local names, sign = sound_connections.icon_names(tile.thing)
				if tile.thing.kind == "program" and not icons_asked[sign] then
					icons_asked[sign] = true
					o.icon(names, function(image)
						if is_closed or not image then return end
						icons[sign] = image
						changed()
					end)
				end
			end
		end
		-- Asks for the windows' titles again and again: they change without the graph changing.
		request_window_titles_repeatedly = function()
			--: returns()
			if is_closed then return end
			around.timers:schedule_after(other_windows.WINDOW_TITLE_POLLING_INTERVAL_MS, request_window_titles_repeatedly)
			o.windows(function(all)
				local now = graph
				if is_closed or not all or not now or other_windows.have_same_window_identities(all, windows) then return end
				windows = all
				took(now)
			end)
		end
		local view = nil --: is(view, Optional(way.View))
		-- The view is told once there is something to show: the window gets its size from that.
		local function tell()
			--: returns()
			if is_told then return end
			is_told = true
			told(view)
		end
		-- Asks the keeper what is remembered, and takes the graph that was looked at with that.
		local function look_kept(looked)
			--: is(looked, Json)
			--: returns()
			reach.call(at, "read_connections", nil, function(kept_now)
				if is_closed then return end
				took(read_graph(o.sound_connection_json_codecs, looked, kept_now.discriminator == "done" and kept_now.value.value or nil))
				tell()
			end)
		end
		local function look()
			--: returns()
			reach.call(graph_at, "read_graph", nil, function(result)
				if is_closed then return end
				local chosen = first
				if chosen and not is_told then
					local now, why = nil, "no longer there" --: is(now, Optional(sound_connections.Graph))
					if result.discriminator == "done" then now = read_graph(o.sound_connection_json_codecs, result.value.value, nil) else why = results.error_message_from_result(result):gsub("%.$", "") end
					local is_there = false
					for _, one in ipairs(now and now.things or {}) do is_there = is_there or one.key == chosen end
					if not now or not is_there then
						is_told = true
						local shown = view
						if shown then shown.close(function() end) end
						around.refuse("Can't open “" .. around.resource.name .. "”: " .. why .. ".")
						return told(nil)
					end
					took(now)
					local tile = laid.of_thing[chosen]
					if tile then
						choice:set_selected_keys_and_activate_first({ tile })
						choice:set_active_key(tile)
					end
					-- It is done: there is a graph.
					if result.discriminator == "done" then look_kept(result.value.value) else end
				elseif result.discriminator == "done" then
					-- Taken once the keeper answered: where a tile is depends on what is remembered, and a tile keeps its place.
					look_kept(result.value.value)
					return
				else
					graph, trouble = nil, results.error_message_from_result(result)
					laid = sound_connections.layout_graph({ things = {}, lines = {}, kept = {} }, {}, {})
					order, places = {}, {}
					stop_levels()
					changed()
				end
				if is_told then return end
				is_told = true
				told(view)
			end)
		end
		local function pair_of(from, to)
			--: is(from, String); is(to, String)
			--: returns(Ends)
			local ends = { from = from, to = to, from_name = name_of(from), to_name = name_of(to) } --: is(ends, Ends)
			return ends
		end
		-- Calls a function of the graph (connect, disconnect) or of the keeper: told_(nil, what it gave), or told_(why) without the period.
		local function ask(name, given, told_)
			--: is(name, String); is(given, Optional(Json)); is(told_, Function({ Optional(String), Optional(Json) }, {}))
			--: returns()
			reach.call((name == "connect" or name == "disconnect") and graph_at or at, name, given, function(result)
				if result.discriminator == "done" then return told_(nil, result.value.value) end
				told_((results.error_message_from_result(result):gsub("%.$", "")), nil)
			end)
		end
		-- Does a step (is_forth) or undoes it, one call after the other, and looks again. told_(why, how many calls were done before the one that failed), or
		-- told_(nil, how many there were). is_first: what it made is remembered as the things are now, and the step notes what that is.
		local function run(step, is_forth, is_first, told_)
			--: is(step, Step); is(is_forth, Boolean); is(is_first, Boolean); is(told_, Function({ Optional(String), Number }, {}))
			--: returns()
			local calls = {} --: is(calls, List(Function({ Function({ Optional(String) }, {}) }, {})))
			local function change(ends, verb)
				--: is(ends, Ends); is(verb, String)
				--: returns()
				calls[#calls + 1] = function(go)
					if verb == "disconnect" then keeps[ends.from], keeps[ends.to] = true, true end
					ask(verb, o.sound_connection_json_codecs.connection_keys_json_codec.write({ source_key = ends.from, destination_key = ends.to }, ""), function(why)
						go(why and ("Can't %s “%s” %s “%s”: %s."):format(verb, ends.from_name, verb == "connect" and "to" or "from", ends.to_name, why) or nil)
					end)
				end
			end
			-- name: "forget_connection" or "add_connection".
			local function keep(kept, name)
				--: is(kept, connection_store.SavedConnection); is(name, String)
				--: returns()
				calls[#calls + 1] = function(go)
					ask(name, o.sound_connection_json_codecs.saved_connection_json_codec.write(kept, ""), function(why)
						go(why and ("Can't %s the connection: %s."):format(name == "forget_connection" and "forget" or "remember", why) or nil)
					end)
				end
			end
			if is_forth then
				for _, one in ipairs(step.cut) do change(one, "disconnect") end
				for _, one in ipairs(step.forgotten) do keep(one, "forget_connection") end
				for _, one in ipairs(step.made) do
					change(one, "connect")
					if is_first then
						calls[#calls + 1] = function(go)
							ask("remember_connection", o.sound_connection_json_codecs.connection_keys_json_codec.write({ source_key = one.from, destination_key = one.to }, ""), function(why, value)
								if why then return go(("Can't remember the connection: %s."):format(why)) end
								local is_read, remembered = pcall(function() return o.sound_connection_json_codecs.remembered_connection_json_codec.read(value) end)
								if not is_read then remembered = nil end
								if remembered and remembered.is_new then step.remembered[#step.remembered + 1] = remembered.connection end
								go(nil)
							end)
						end
					end
				end
				if not is_first then for _, one in ipairs(step.remembered) do keep(one, "add_connection") end end
			else
				for _, one in ipairs(step.made) do change(one, "disconnect") end
				for _, one in ipairs(step.remembered) do keep(one, "forget_connection") end
				for _, one in ipairs(step.forgotten) do keep(one, "add_connection") end
				for _, one in ipairs(step.cut) do change(one, "connect") end
			end
			local at_call = 0
			local function go(why)
				--: is(why, Optional(String))
				local call = not why and calls[at_call + 1] or nil
				if call then
					at_call = at_call + 1
					return call(go)
				end
				if not is_closed then look() end
				told_(why, why and at_call - 1 or at_call)
			end
			go(nil)
		end
		-- Does what a person asked for, and hands it to the window to be undone if any of it was done. after(): all of it was.
		local function carry_out(step, after)
			--: is(step, Step); is(after, Optional(Function({}, {})))
			--: returns()
			run(step, true, true, function(why, count)
				if is_closed then return end
				if why then around.show_message(why) end
				if count > 0 then
					around.did({ text = step.text, back = function(done) run(step, false, false, function(trouble) done(trouble) end) end, forth = function(done) run(step, true, false, function(trouble) done(trouble) end) end })
				end
				if not why and after then after() end
			end)
		end
		local function forget_all(lines)
			--: is(lines, List(Line))
			--: returns()
			local first = lines[1]
			local step = { text = #lines == 1 and first and ("forget the connection from “%s” to “%s”"):format(name_of(first.from), name_of(first.to)) or ("forget %d connections"):format(#lines), cut = {}, made = {}, forgotten = {}, remembered = {} } --: is(step, Step)
			for _, line in ipairs(lines) do for _, one in ipairs(line.remembered) do step.forgotten[#step.forgotten + 1] = one end end
			carry_out(step, nil)
		end

		-- Where a line begins and ends: the middles of the sides of its tiles that face each other.
		local function ends_of(line)
			--: is(line, Line)
			--: returns(Optional(Number), Optional(Number), Optional(Number), Optional(Number))
			local from, to = laid.by_key[line.from], laid.by_key[line.to]
			if not from or not to then return nil end
			return from.x + from.w, from.y + from.h / 2, to.x, to.y + to.h / 2
		end
		local function tile_at(x, y)
			--: is(x, Number); is(y, Number)
			--: returns(Optional(Tile))
			for _, tile in ipairs(laid.tiles) do if x >= tile.x and y >= tile.y and x < tile.x + tile.w and y < tile.y + tile.h then return tile end end
			return nil
		end
		-- The line nearest to a place, if it's within `near` of it, and how far along it that is.
		local function line_at(x, y, near)
			--: is(x, Number); is(y, Number); is(near, Number)
			--: returns(Optional(Line), Number)
			local best, best_far, best_along = nil, near, 0 --: is(best, Optional(Line))
			for _, line in ipairs(laid.lines) do
				local x0, y0, x1, y1 = ends_of(line)
				if x0 and y0 and x1 and y1 then
					local far, along = sound_connections.distance_to_polyline(sound_connections.curve(x0, y0, x1, y1, POINTS), x, y)
					if far <= best_far then best, best_far, best_along = line, far, along end
				end
			end
			return best, best_along
		end
		-- Whether a tile can take what is held: a tile takes one that sound can go to or come from, the end of a line one that can be at that end.
		local function takes(tile, now)
			--: is(tile, Tile); is(now, Held)
			--: returns(Boolean)
			if now.discriminator == "tile" then
				local from = laid.by_key[now.key]
				return from ~= nil and from ~= tile and (sound_connections.can_connect(from, tile) or sound_connections.can_connect(tile, from))
			end
			local line = laid.line_by_key[now.key]
			local stays = line and laid.by_key[now.is_from and line.to or line.from]
			if not stays then return false end
			if now.is_from then return sound_connections.can_connect(tile, stays) end
			return sound_connections.can_connect(stays, tile)
		end
		local function point(at_)
			--: is(at_, planes.PlanePointerEvent)
			--: returns()
			local now = held
			if not now or now.by_keys then return end
			now.now_x, now.now_y = at_.x, at_.y
			if not now.is_moved and (at_.x - now.x) ^ 2 + (at_.y - now.y) ^ 2 < (TINY * at_.units_per_pixel) ^ 2 then return end
			now.is_moved = true
			local tile = tile_at(at_.x, at_.y)
			now.over = tile and takes(tile, now) and tile.key or nil
			changed()
		end
		-- Connects two tiles, whichever of them gives, and chooses the line.
		local function join(from, to)
			--: is(from, Tile); is(to, Tile)
			--: returns()
			local giver, taker = from, to
			if not sound_connections.can_connect(from, to) then giver, taker = to, from end
			local gives, takes_ = giver.gives_key, taker.takes_key
			if not gives or not takes_ then return end
			local key = "line\n" .. giver.key .. "\n" .. taker.key
			carry_out({ text = ("connect “%s” to “%s”"):format(name_of(gives), name_of(takes_)), cut = {}, made = { pair_of(gives, takes_) }, forgotten = {}, remembered = {} }, function()
				choice:set_selected_keys_and_activate_first({ key })
				choice:set_active_key(key)
			end)
		end
		local function go_to(key)
			--: is(key, String)
			--: returns()
			choice:set_selected_keys_and_activate_first({ key })
			choice:set_active_key(key)
			local line, tile = laid.line_by_key[key], laid.by_key[key]
			local x0, y0, x1, y1 = nil, nil, nil, nil --: is(x0, Optional(Number)); is(y0, Optional(Number)); is(x1, Optional(Number)); is(y1, Optional(Number))
			if line then x0, y0, x1, y1 = ends_of(line) end
			if x0 and y0 and x1 and y1 then plane:scroll_into_view({ x = min(x0, x1), y = min(y0, y1), width = abs(x1 - x0), height = max(1, abs(y1 - y0)) }) end
			if tile then plane:scroll_into_view({ x = tile.x, y = tile.y, width = tile.w, height = tile.h }) end
			changed()
		end
		-- The lines from the top: by where their giver is, then their taker.
		local function lines_down()
			--: returns(List(Line))
			local all = {} --: is(all, List(Line))
			for i, line in ipairs(laid.lines) do all[i] = line end
			local function height(key)
				--: is(key, String)
				--: returns(Number)
				local tile = laid.by_key[key]
				return tile and tile.y or 0
			end
			table.sort(all, function(a, b)
				local ya, yb = height(a.from), height(b.from)
				if ya ~= yb then return ya < yb end
				ya, yb = height(a.to), height(b.to)
				if ya ~= yb then return ya < yb end
				return a.key < b.key
			end)
			return all
		end
		-- The tiles that the one can be connected with, from the left and the top.
		local function targets_of(tile)
			--: is(tile, Tile)
			--: returns(List(Tile))
			local all = {} --: is(all, List(Tile))
			for _, other in ipairs(laid.tiles) do
				if other ~= tile and (sound_connections.can_connect(tile, other) or sound_connections.can_connect(other, tile)) then all[#all + 1] = other end
			end
			table.sort(all, function(a, b)
				if a.column ~= b.column then return a.column < b.column end
				return a.y < b.y
			end)
			return all
		end
		local function aim(now, from, target)
			--: is(now, Held); is(from, Tile); is(target, Tile)
			--: returns()
			now.over, now.now_x, now.now_y = target.key, target.column > from.column and target.x or target.x + target.w, target.y + target.h / 2
			plane:scroll_into_view({ x = target.x, y = target.y, width = target.w, height = target.h })
		end
		-- name: "up", "down", "left", "right", "home" or "end".
		local function move_keys(name)
			--: is(name, String)
			--: returns()
			local active = choice:get_active_key()
			local tile, line = active and laid.by_key[active] or nil, active and laid.line_by_key[active] or nil
			local first, last = laid.tiles[1], laid.tiles[#laid.tiles]
			if name == "home" or name == "end" or not tile and not line then
				local to = name == "end" and last or first
				if to then go_to(to.key) end
				return
			end
			if tile and (name == "up" or name == "down") then
				local best = nil --: is(best, Optional(Tile))
				for _, other in ipairs(laid.tiles) do
					if other.column == tile.column and (name == "down" and other.y > tile.y and (not best or other.y < best.y) or name == "up" and other.y < tile.y and (not best or other.y > best.y)) then best = other end
				end
				if best then go_to(best.key) end
			elseif tile then
				local is_right = name == "right"
				for _, one in ipairs(lines_down()) do
					if is_right and one.from == tile.key or not is_right and one.to == tile.key then return go_to(one.key) end
				end
				local best, best_far = nil, 0 --: is(best, Optional(Tile))
				for _, other in ipairs(laid.tiles) do
					if is_right and other.column > tile.column or not is_right and other.column < tile.column then
						-- The nearest column first, then the nearest height.
						local far = abs(other.column - tile.column) * 1e6 + abs(other.y + other.h / 2 - tile.y - tile.h / 2)
						if not best or far < best_far then best, best_far = other, far end
					end
				end
				if best then go_to(best.key) end
			elseif line and (name == "left" or name == "right") then go_to(name == "left" and line.from or line.to)
			elseif line then
				local all = lines_down()
				for i, one in ipairs(all) do
					local to = one == line and all[i + (name == "down" and 1 or -1)] or nil
					if to then return go_to(to.key) end
				end
			end
		end
		local function press_key(name)
			--: is(name, String)
			--: returns(Boolean)
			local now = held
			if now and now.by_keys then
				local from = laid.by_key[now.key]
				local all = from and targets_of(from) or {}
				local by = (name == "down" or name == "right") and 1 or (name == "up" or name == "left") and -1 or 0
				if name == "escape" or not from or #all == 0 then held = nil
				elseif name == "enter" then
					local to = now.over and laid.by_key[now.over] or nil
					held = nil
					if to then join(from, to) end
				elseif by ~= 0 then
					local at = 1
					for i, one in ipairs(all) do if one.key == now.over then at = i end end
					local target = all[max(1, min(#all, at + by))]
					if target then aim(now, from, target) end
				else return false end
				changed()
				return true
			end
			if name == "enter" then
				local active = choice:get_active_key()
				local tile = active and laid.by_key[active] or nil
				local all = tile and targets_of(tile) or {}
				local first = all[1]
				if not tile or not first then return false end
				-- It begins at the first that it isn't connected with yet.
				for i = #all, 1, -1 do
					local one = all[i]
					local line = one and (laid.line_by_key["line\n" .. tile.key .. "\n" .. one.key] or laid.line_by_key["line\n" .. one.key .. "\n" .. tile.key])
					if one and (not line or #line.pairs == 0) then first = one end
				end
				local new = { discriminator = "tile", key = tile.key, is_from = false, x = 0, y = 0, now_x = 0, now_y = 0, is_moved = true, over = nil, by_keys = true } --: is(new, Held)
				aim(new, tile, first)
				held, uses_keys = new, true
				changed()
				return true
			end
			if name == "escape" then
				if choice.selected_count == 0 then return false end
				choice:set_selected_keys({})
				-- Nothing is chosen, so the keys are on nothing.
				uses_keys = false
				changed()
				return true
			end
			if name ~= "up" and name ~= "down" and name ~= "left" and name ~= "right" and name ~= "home" and name ~= "end" then return false end
			uses_keys = true
			move_keys(name)
			changed()
			return true
		end
		local hand = { on_key = press_key, on_pointer_down = function(at_)
			if at_.button ~= "left" then return end
			uses_keys = false
			local tile = tile_at(at_.x, at_.y)
			local line, along = nil, 0 --: is(line, Optional(Line))
			if not tile then line, along = line_at(at_.x, at_.y, NEAR * at_.units_per_pixel) end
			local key = tile and tile.key or line and line.key or nil
			if not key then
				held = nil
				choice:set_selected_keys({})
				return changed()
			end
			if at_.is_ctrl_pressed then choice:toggle_key(key) else
				choice:set_selected_keys_and_activate_first({ key })
				choice:set_active_key(key)
			end
			held = { discriminator = tile and "tile" or "line", key = key, is_from = along < END, x = at_.x, y = at_.y, now_x = at_.x, now_y = at_.y, is_moved = false, over = nil, by_keys = false }
			-- The middle of a line holds neither end.
			if line and along >= END and along <= 1 - END then held = nil end
			changed()
		end, on_pointer_move = point, on_pointer_up = function(at_)
			point(at_)
			local now = held
			held = nil
			if not now or not now.is_moved then return changed() end
			local onto = now.over
			if now.discriminator == "tile" then
				local from, to = laid.by_key[now.key], onto and laid.by_key[onto] or nil
				if from and to then join(from, to) end
			else
				local line = laid.line_by_key[now.key]
				local stays = line and laid.by_key[now.is_from and line.to or line.from]
				local was = line and (now.is_from and line.from or line.to)
				local other = onto and laid.by_key[onto] or nil
				if line and stays and was and onto ~= was then
					local from, to = other and (now.is_from and other.gives_key or stays.gives_key) or nil, other and (now.is_from and stays.takes_key or other.takes_key) or nil
					local step = { text = ("disconnect “%s” from “%s”"):format(name_of(line.from), name_of(line.to)), cut = {}, made = {}, forgotten = {}, remembered = {} } --: is(step, Step)
					for i, pair in ipairs(line.pairs) do step.cut[i] = pair_of(pair.from, pair.to) end
					if from and to then
						step.text = ("connect “%s” to “%s” instead of “%s”"):format(name_of(from), name_of(to), name_of(was))
						for i, one in ipairs(line.remembered) do step.forgotten[i] = one end
						step.made[1] = pair_of(from, to)
					end
					if #step.cut + #step.made > 0 then carry_out(step, nil) end
				end
			end
			changed()
		end, cancel_stroke = function()
			local was = held ~= nil
			held = nil
			if was then changed() end
			return was
		end, get_cursor_shape = function() return nil end } --: is(hand, planes.PlaneTool)

		local source = { count_items = function()
			noted:record_read("")
			return #order
		end, find_key_at = function(i) return order[i] end, find_index_of = function(key) return places[key], false end, get_name = function(key)
			local line = laid.line_by_key[key]
			if line then return name_of(line.from) .. " to " .. name_of(line.to) .. (#line.pairs == 0 and ", not connected" or "") end
			local tile = laid.by_key[key]
			return tile and tile.title or key
		end } --: is(source, controls.ItemSource)
		local list = lists.new({ name = "Sound connections", item_source = source, source_queries = kept:get_item_query_queue():create_queries_for_source(source), list_selection = choice, open_items = function() end })

		local function rules_now()
			--: returns(looks.StyleSheet, seens.Document)
			local document, known = around.get_theme("sound_connections", around.resource).document, rules
			if known and known.of == document then return known.sheet, document end
			local ink, accent = looks.create_color("sound-ink", document.ink), looks.create_color("sound-accent", document.accent)
			local sheet = looks.create_style_sheet({
				sound_small = { element_kind = "mark", font_size_rem = 0.75, text_color = looks.create_color("sound-pale", document.pale), padding_inline_start_rem = (ICON + 2 * INSET) / 12 - 0.55, padding_inline_end_rem = 0.5, conditional_styles = { { state_name = ABSENT, opacity = PALE }, { state_name = DIM, opacity = 0.35 } } },
				sound_tile = { element_kind = "mark", corner_radius_rem = 8 / 14, font_size_rem = 0.875, text_color = ink, padding_inline_start_rem = (ICON + 2 * INSET) / 14, padding_inline_end_rem = 0.5, padding_top_rem = 0.45, conditional_styles = { { state_name = ABSENT, opacity = PALE }, { state_name = DIM, opacity = 0.35 }, { state_name = TARGET, border_color = accent, outline_color = accent }, { is_selected_or_checked = true, border_color = accent }, { state_name = KEYS, border_color = accent, outline_color = accent } } },
				sound_head = { element_kind = "mark", font_size_rem = 0.8125, text_color = looks.create_color("sound-pale", document.pale) },
				-- What the keys do while connecting, in the row of the heads.
				sound_hint = { element_kind = "mark", font_size_rem = 0.8125, text_color = ink, text_align = "center" },
				-- What the keys are on is shown at the tile or line, so the plane itself has no ring.
				sound_plane = { element_kind = "plane", conditional_styles = { { is_focused = true, outline_color = looks.NONE } } },
				sound_program = { element_kind = "mark", font_size_rem = 0.8125, text_color = ink, padding_inline_start_rem = (SMALL_ICON * 2) / 13 },
				sound_place = { element_kind = "mark", corner_radius_rem = 8 / 14, font_size_rem = 0.875, text_color = ink, padding_inline_start_rem = INSET / 14, padding_inline_end_rem = 0.5, padding_top_rem = 0.3, conditional_styles = { { state_name = ABSENT, opacity = PALE }, { state_name = DIM, opacity = 0.35 }, { state_name = TARGET, border_color = accent, outline_color = accent }, { is_selected_or_checked = true, border_color = accent }, { state_name = KEYS, border_color = accent, outline_color = accent } } },
			})
			rules = { of = document, sheet = sheet }
			return sheet, document
		end

		local over = { version = 0, draw = function(list_, w)
			local _, document = rules_now()
			local scale = w / max(1, laid.w)
			local now, moves = levels_now()
			local chosen = {} --: is(chosen, Set(String))
			for key in pairs(choice:get_selected_key_set()) do chosen[key] = true end
			local path, holding = sound_connections.on_path(laid, chosen), held
			if holding and not holding.is_moved then holding = nil end
			local time = around.now_ms()
			local passed = min(0.1, (time - (flowed_ms or time)) / 1000)
			flowed_ms = time
			for _, line in ipairs(laid.lines) do
				local key = line.key
				local x0, y0, x1, y1 = ends_of(line)
				if not (x0 and y0 and x1 and y1) then continue end
				-- The end that is dragged is at the pointer.
				if holding and holding.discriminator == "line" and holding.key == key then
					if holding.is_from then x0, y0 = holding.now_x, holding.now_y else x1, y1 = holding.now_x, holding.now_y end
				end
				local points, long = sound_connections.curve(x0 * scale, y0 * scale, x1 * scale, y1 * scale, POINTS)
				local loud = line.is_busy and heard(now[line.from] or 0) or 0
				local faint = path and not path[key] and 0.25 or 1
				local wide, color = (chosen[key] and THIN + 1.5 or THIN) * scale, chosen[key] and document.accent or document.ink
				if uses_keys and not (holding and holding.by_keys) and choice:is_key_active(key) then list_:stroke(points, wide + HALO * scale, thin(document.ink, 0.3)) end
				if #line.pairs == 0 then
					for from = 0, long, (DASH + DASH_ROOM) * scale do
						local dash = part(points, from, min(long, from + DASH * scale))
						if #dash >= 4 then list_:stroke(dash, wide, thin(color, (chosen[key] and 1 or PALE) * faint)) end
					end
					continue
				end
				-- The line itself is still; one that the session manager made is fainter than one a person made.
				list_:stroke(points, wide, thin(color, (chosen[key] and 1 or line.made_by == "user" and 0.45 or 0.3) * faint))
				if #line.remembered > 0 and not (holding and holding.discriminator == "line" and holding.key == key) then
					local dot = DOT * scale
					for _, at_ in ipairs({ { x0 * scale, y0 * scale }, { x1 * scale, y1 * scale } }) do
						list_:round_rect((at_[1] or 0) - dot / 2, (at_[2] or 0) - dot / 2, dot, dot, dot / 2, thin(color, (chosen[key] and 1 or 0.7) * faint), 0, nil)
					end
				end
				-- Stripes only while it sounds: they move by how loud it is since they were last drawn, so that a change of level doesn't make them jump.
				local flowed = ((flows[key] or 0) + (SLOW + FAST * loud) * passed) % (STRIPE + ROOM)
				flows[key] = flowed
				if loud > 0 then
					local step = (STRIPE + ROOM) * scale
					for from = flowed * scale - step, long, step do
						local stripe = part(points, max(0, from), min(long, from + STRIPE * scale))
						if #stripe >= 4 then list_:stroke(stripe, (NARROW + (WIDE - NARROW) * loud) * scale, thin(document.accent, faint)) end
					end
				end
			end
			if holding and holding.discriminator == "tile" then
				local from = laid.by_key[holding.key]
				if from then
					-- Of one that gives and takes, the side that the pointer left it on says which.
					local gives = from.gives_key ~= nil and (from.takes_key == nil or holding.now_x > from.x + from.w / 2)
					local x0, y0 = (gives and from.x + from.w or holding.now_x) * scale, (gives and from.y + from.h / 2 or holding.now_y) * scale
					local x1, y1 = (gives and holding.now_x or from.x) * scale, (gives and holding.now_y or from.y + from.h / 2) * scale
					list_:stroke((sound_connections.curve(x0, y0, x1, y1, POINTS)), (THIN + 1) * scale, thin(document.accent, holding.over and 1 or 0.6))
				end
			end
			-- The picture of a thing, or a plain square where it has none.
			local function picture(thing, x, y, side, faint)
				--: is(thing, sound_connections.Thing); is(x, Number); is(y, Number); is(side, Number); is(faint, Number)
				--: returns()
				local _, sign = sound_connections.icon_names(thing)
				local icon = icons[sign]
				if icon then
					local pictured = display.new()
					pictured:shape({ x = x, y = y, width = side, height = side }, { discriminator = "image", image = icon, x = x, y = y, width = side, height = side })
					list_:group(pictured, { opacity = faint })
				else list_:round_rect(x, y, side, side, side / 5, thin(thing.kind == "program" and document.accent or document.pale, 0.35 * faint), 0, nil) end
			end
			for _, group in ipairs(laid.groups) do
				list_:round_rect(group.x * scale, group.y * scale, group.w * scale, group.h * scale, 10 * scale, thin(document.ink, 0.06), scale, thin(document.line, 0.8))
				picture(group.thing, (group.x + SMALL_ICON / 2) * scale, (group.y + (sound_connections.NAMED - SMALL_ICON) / 2) * scale, SMALL_ICON * scale, 1)
			end
			for _, tile in ipairs(laid.tiles) do
				local faint = (path and not path[tile.key] and 0.35 or 1) * (sound_connections.is_absent(tile.key) and PALE or 1)
				local x, y, wide, high = tile.x * scale, tile.y * scale, tile.w * scale, tile.h * scale
				list_:round_rect(x, y, wide, high, 8 * scale, thin(document.raised, faint), scale, thin(document.line, faint))
				-- Where the keys are: a band around the tile, wider than the outline of the tiles that could take a connection.
				if uses_keys and (holding and holding.by_keys and holding.over == tile.key or not (holding and holding.by_keys) and choice:is_key_active(tile.key)) then
					list_:round_rect(x - KEYS_BAND * scale, y - KEYS_BAND * scale, wide + 2 * KEYS_BAND * scale, high + 2 * KEYS_BAND * scale, (8 + KEYS_BAND) * scale, 0, KEYS_BAND * scale, document.accent)
				end
				-- A place of a program has no picture: the program's is above it.
				local pictured = tile.group and 0 or ICON + INSET
				if not tile.group then picture(tile.thing, x + INSET * scale, y + (tile.h - ICON) / 2 * scale, ICON * scale, faint) end
				local level = now[tile.key] or 0
				local room = tile.w - pictured - 2 * INSET
				local left, top = x + (pictured + INSET) * scale, y + (tile.h - (tile.group and 7 or INSET) - METER) * scale
				list_:round_rect(left, top, room * scale, METER * scale, METER / 2 * scale, thin(document.ink, 0.12 * faint), 0, nil)
				local share = heard(level)
				if share > 0 then list_:round_rect(left, top, room * share * scale, METER * scale, METER / 2 * scale, thin(document.accent, faint), 0, nil) end
			end
			saw(moves)
		end } --: is(over, planes.PlaneOverlay)

		local function action(id, run)
			--: is(id, String); is(run, Function({}, {}))
			--: returns(invoking.Action)
			return { id = id, required_parameters = {}, run = function(_, context)
				run()
				context.finish()
			end }
		end
		-- The lines that else lead what one chosen line carries to devices, and those that lead devices into what it goes to: what "plugging a program into another" leaves as it was.
		local function beside_chosen()
			--: returns(sound_connections.Others)
			local lines = chosen_lines()
			local line = #lines == 1 and lines[1] or nil
			local to = line and laid.by_key[line.to]
			local out = { hears = {}, heard_by = {} } --: is(out, sound_connections.Others)
			if not line or not to or to.thing.kind ~= "program" then return out end
			local others = sound_connections.find_other_connections(laid, line)
			for _, one in ipairs(others.hears) do
				local from = laid.by_key[one.from]
				if from and from.thing.kind == "device" then out.hears[#out.hears + 1] = one end
			end
			for _, one in ipairs(others.heard_by) do
				local taker = laid.by_key[one.to]
				if taker and taker.thing.kind == "device" then out.heard_by[#out.heard_by + 1] = one end
			end
			return out
		end
		local function disconnect_all(lines)
			--: is(lines, List(Line))
			--: returns()
			local first = lines[1]
			local step = { text = #lines == 1 and first and ("disconnect “%s” from “%s”"):format(name_of(first.from), name_of(first.to)) or ("disconnect %d connections"):format(#lines), cut = {}, made = {}, forgotten = {}, remembered = {} } --: is(step, Step)
			for _, line in ipairs(lines) do for _, pair in ipairs(line.pairs) do step.cut[#step.cut + 1] = pair_of(pair.from, pair.to) end end
			carry_out(step, nil)
		end

		local own = { page = function()
			noted:record_read("")
			local sheet, document = rules_now()
			if plane.tool ~= hand then
				plane:set_tool(hand)
				plane:set_fit_mode("whole")
			end
			local why = trouble
			if why then
				return { title = "Sound connections", style_sheet = document.sheet, header_elements = {}, main_element = { discriminator = "text", key = "trouble", text = "Can't show sound connections: " .. (why:gsub("%.$", "")) .. "." } }
			end
			local chosen = {} --: is(chosen, Set(String))
			for key in pairs(choice:get_selected_key_set()) do chosen[key] = true end
			local path, holding = sound_connections.on_path(laid, chosen), held
			if holding and not holding.is_moved then holding = nil end
			local marks = {} --: is(marks, List(planes.PlaneMark))
			local edge, high = sound_connections.EDGE, sound_connections.HEAD
			local aimed = holding and holding.by_keys and holding.over
			if holding and aimed then
				-- In place of the heads, so that nothing moves when it comes and goes.
				marks[1] = { key = "connecting", style_rule = sheet.sound_hint, x = edge, y = edge, width = laid.w - 2 * edge, height = high, text = ("Connect “%s” to “%s”: Enter. Cancel: Escape."):format(name_of(holding.key), name_of(aimed)) }
			else
				marks[1] = { key = "from", style_rule = sheet.sound_head, x = edge, y = edge, width = sound_connections.WIDE, height = high, text = "Audio from" }
				marks[2] = { key = "to", style_rule = sheet.sound_head, x = edge + sound_connections.WIDE + sound_connections.BETWEEN, y = edge, width = sound_connections.WIDE, height = high, text = "Audio to" }
			end
			for _, group in ipairs(laid.groups) do marks[#marks + 1] = { key = group.key, style_rule = sheet.sound_program, x = group.x, y = group.y, width = group.w, height = sound_connections.NAMED, text = group.title } end
			for _, tile in ipairs(laid.tiles) do
				local states = {} --: is(states, List(String))
				if path and not path[tile.key] then states[#states + 1] = DIM end
				if sound_connections.is_absent(tile.key) then states[#states + 1] = ABSENT end
				if holding and takes(tile, holding) and tile.key ~= holding.key then states[#states + 1] = TARGET end
				if uses_keys and (holding and holding.by_keys and holding.over == tile.key or not (holding and holding.by_keys) and choice:is_key_active(tile.key)) then states[#states + 1] = KEYS end
				if tile.thing.is_busy then states[#states + 1] = BUSY end
				marks[#marks + 1] = { key = tile.key, style_rule = tile.group and sheet.sound_place or sheet.sound_tile, state_names = states, x = tile.x, y = tile.y, width = tile.w, height = tile.h, text = tile.title }
				local small = tile.small
				if small then marks[#marks + 1] = { key = tile.key .. "\nsmall", style_rule = sheet.sound_small, state_names = states, x = tile.x, y = tile.y + SMALL_AT, width = tile.w, height = tile.h - SMALL_AT - INSET, text = small } end
			end
			over.version = over.version + 1
			local top = {} --: is(top, List(things.PageElement))
			if graph and #laid.tiles == 0 then top[1] = { discriminator = "text", key = "none", text = shows_everything and "No audio devices or apps" or "Nothing is playing or recording" } end
			return { title = "Sound connections", style_sheet = document.sheet, header_elements = top, main_element = { discriminator = "plane", key = "sounds", style_rule = sheet.sound_plane, accessible_name = "Sound connections", content_width = laid.w, content_height = laid.h, plane_view = plane, overlay = over, marks = marks, list_box = list } }
		end, size = function(w, h)
			return max(320, min(w or laid.w, laid.w)), max(160, min(h or laid.h, laid.h))
		end, zoom = function(by)
			if by then plane:zoom_by(by) else plane:reset_zoom() end
		end, serialize_state = function()
			return { discriminator = "object", fields = { shows_everything = shows_everything } }
		end, actions = function()
			noted:record_read("")
			local out = {} --: is(out, List(invoking.Action))
			local lines, beside = chosen_lines(), beside_chosen()
			local connected, remembered = {}, {} --: is(connected, List(Line)); is(remembered, List(Line))
			for _, line in ipairs(lines) do
				if #line.pairs > 0 then connected[#connected + 1] = line end
				if #line.remembered > 0 then remembered[#remembered + 1] = line end
			end
			if #connected > 0 then out[#out + 1] = action("disconnect_audio", function() disconnect_all(connected) end) end
			if #remembered > 0 then out[#out + 1] = action("forget_audio_connection", function() forget_all(remembered) end) end
			if #beside.heard_by > 0 then out[#out + 1] = action("disconnect_audio_from_outputs", function() disconnect_all(beside.heard_by) end) end
			if #beside.hears > 0 then out[#out + 1] = action("disconnect_audio_inputs", function() disconnect_all(beside.hears) end) end
			out[#out + 1] = action(shows_everything and "hide_idle_audio" or "show_idle_audio", function()
				shows_everything = not shows_everything
				local now = graph
				if now then took(now) end
				around.on_state_changed()
			end)
			return out
		end, label = function(id)
			local lines, beside = chosen_lines(), beside_chosen()
			local line = lines[1]
			if id == "forget_audio_connection" then
				local count = 0
				for _, one in ipairs(lines) do if #one.remembered > 0 then count = count + 1 end end
				return count > 1 and ("Forget %d connections"):format(count) or nil
			end
			if id == "disconnect_audio" and #lines == 1 and line then return ("Disconnect “%s” from “%s”"):format(name_of(line.from), name_of(line.to)) end
			local other = id == "disconnect_audio_from_outputs" and beside.heard_by or id == "disconnect_audio_inputs" and beside.hears or nil
			local first = other and other[1]
			if other and #other == 1 and first then return ("Disconnect “%s” from “%s”"):format(name_of(first.from), name_of(first.to)) end
			return nil
		end, check_for_changes = look, reload = function(done)
			look()
			done(nil)
		end, close = function(done)
			is_closed = true
			stop_levels()
			done()
		end } --: is(own, way.View)
		view = own
		local function hear(event)
			--: is(event, carried.EncodedSubscriptionEvent)
			--: returns()
			if is_closed then return end
			if event.discriminator == "heard" then look() elseif event.discriminator == "started" and event.can_have_missed_events then look() else return end
		end
		local following, following_kept = reach.follow(graph_at, "subscribe_to_changes", hear), reach.follow(at, "subscribe_to_changes", hear)
		local close = own.close
		own.close = function(done)
			following.cancel()
			following_kept.cancel()
			close(done)
		end
		look()
	end
	local own = { id = of and of.id or "sound_connections", supported_type_name = of and of.shows or "audio_io.connection_store.ConnectionStore", open = open } --: is(own, way.Viewer)
	return own
end
