-- Announces what plays to the desktop over MPRIS (D-Bus, org.mpris.MediaPlayer2.pdog), so that its media keys and its "now playing" display reach the app while
-- none of its windows has the keyboard. It serves the interfaces org.mpris.MediaPlayer2 and org.mpris.MediaPlayer2.Player for the one thing that
-- pdog.exclusive_playback's remote() gives. data/dbus/org.mpris.MediaPlayer2*.xml have the specification's interfaces.
--
--   mpris_service.announce({ stage, bus, url_of, provide_cover_art, instance, soon })
--     bus(): a connection to the session bus of its own (dbus.service's Bus), asked for when something first plays, and again with a later file if it was lost.
--       Until then, and without a bus, nothing is done
--     soon(f): runs f() once what happens now is over: a file that follows another is gone and there again in between, which nobody has to hear of
--     url_of(at): the file's URL, or nil. provide_cover_art(at, announce_cover_art_url): calls announce_cover_art_url(url, remove_cover_art_file), then or later, if there is a picture for the file;
--       remove_cover_art_file() is called once the URL isn't announced any more. instance(): what makes the name different from another running app's, if the name is taken ("Bus Name Policy")
--
-- The name is held only while something can be controlled, so a desktop shows no empty player.
local one_playing = require("pdog.exclusive_playback")
local connections = require("dbus.connection")
local services = require("dbus.service")
local wire = require("dbus.marshaling")

local M = {}

local floor, max = math.floor, math.max

--: Options = {
--:   stage = one_playing.Stage,
--:   bus = Function({}, { services.Bus }),
--:   url_of = Function({ String }, { Optional(String) }),
--:   provide_cover_art = Function({ String, Function({ String, Function({}, {}) }, {}) }, {}),
--:   instance = Function({}, { String }),
--:   soon = Function({ Function({}, {}) }, {}),
--: }
--: is_data_type(Options)
-- A value with its D-Bus type. text: tells it from any other value of that type.
--: Value = {
--:   signature = String,
--:   text = String,
--:   write = Function({ wire.Writer }, {}),
--: }
--: Named = {
--:   name = String,
--:   value = Value,
--: }

local NAME, PATH = "org.mpris.MediaPlayer2.pdog", "/org/mpris/MediaPlayer2"
local ROOT, PLAYER = "org.mpris.MediaPlayer2", "org.mpris.MediaPlayer2.Player"
local PROPERTIES, ERROR = "org.freedesktop.DBus.Properties", "org.freedesktop.DBus.Error."
-- The paths above PATH, with what each has below it, for programs that list a service's objects.
local ABOVE = { ["/"] = "org", ["/org"] = "mpris", ["/org/mpris"] = "MediaPlayer2" } --: is(ABOVE, Map(String, String))
-- "Track_Id": what Metadata has while there is no track.
local NO_TRACK = "/org/mpris/MediaPlayer2/TrackList/NoTrack"
-- Microseconds a second: MPRIS's "Time_In_Us".
local US = 1e6

local function text(value)
	--: is(value, String)
	--: returns(Value)
	-- The bus ends the connection over text that isn't UTF-8, which a file's name can be.
	local valid = wire.is_text(value) and value or ""
	local new = { signature = "s", text = valid, write = function(to) to:s(valid) end } --: is(new, Value)
	return new
end
local function flag(value)
	--: is(value, Boolean)
	--: returns(Value)
	local new = { signature = "b", text = tostring(value), write = function(to) to:b(value) end } --: is(new, Value)
	return new
end
local function real(value)
	--: is(value, Number)
	--: returns(Value)
	local new = { signature = "d", text = ("%.4f"):format(value), write = function(to) to:d(value) end } --: is(new, Value)
	return new
end
local function whole(value)
	--: is(value, Number)
	--: returns(Value)
	local new = { signature = "x", text = ("%.0f"):format(value), write = function(to) to:x(value) end } --: is(new, Value)
	return new
end
local function object_path(value)
	--: is(value, String)
	--: returns(Value)
	local new = { signature = "o", text = value, write = function(to) to:o(value) end } --: is(new, Value)
	return new
end
local function texts(list)
	--: is(list, List(String))
	--: returns(Value)
	local valid = {} --: is(valid, List(String))
	for _, one in ipairs(list) do if wire.is_text(one) then valid[#valid + 1] = one end end
	local new = { signature = "as", text = table.concat(valid, "\0"), write = function(to) wire.write_items(to, 4, valid, function(writer, one) writer:s(one) end) end } --: is(new, Value)
	return new
end
local function write_all(to, all)
	--: is(to, wire.Writer); is(all, List(Named))
	--: returns()
	to:array(8, function()
		for _, one in ipairs(all) do
			to:struct()
			to:s(one.name)
			to:g(one.value.signature)
			one.value.write(to)
		end
	end)
end
local function dictionary(all)
	--: is(all, List(Named))
	--: returns(Value)
	local parts = {} --: is(parts, List(String))
	for _, one in ipairs(all) do parts[#parts + 1] = one.name .. "\0" .. one.value.text end
	local new = { signature = "a{sv}", text = table.concat(parts, "\0"), write = function(to) write_all(to, all) end } --: is(new, Value)
	return new
end

local function described(interface, methods)
	--: is(interface, String); is(methods, String)
	--: returns(String)
	return '<interface name="' .. interface .. '">' .. methods .. "</interface>"
end
local function property_of(one, writes)
	--: is(one, Named); is(writes, Boolean)
	--: returns(String)
	return '<property name="' .. one.name .. '" type="' .. one.value.signature .. '" access="' .. (writes and "readwrite" or "read") .. '"/>'
end
local HEAD = '<!DOCTYPE node PUBLIC "-//freedesktop//DTD D-BUS Object Introspection 1.0//EN" "http://www.freedesktop.org/standards/dbus/1.0/introspect.dtd">\n'
local PLAYER_METHODS = '<method name="Next"/><method name="Previous"/><method name="Pause"/><method name="PlayPause"/><method name="Stop"/><method name="Play"/>'
	.. '<method name="Seek"><arg name="Offset" type="x" direction="in"/></method>'
	.. '<method name="SetPosition"><arg name="TrackId" type="o" direction="in"/><arg name="Position" type="x" direction="in"/></method>'
	.. '<method name="OpenUri"><arg name="Uri" type="s" direction="in"/></method><signal name="Seeked"><arg name="Position" type="x"/></signal>'
local STANDARD = described("org.freedesktop.DBus.Introspectable", '<method name="Introspect"><arg name="xml" type="s" direction="out"/></method>')
	.. described(PROPERTIES, '<method name="Get"><arg name="interface" type="s" direction="in"/><arg name="name" type="s" direction="in"/><arg name="value" type="v" direction="out"/></method>'
		.. '<method name="GetAll"><arg name="interface" type="s" direction="in"/><arg name="values" type="a{sv}" direction="out"/></method>'
		.. '<method name="Set"><arg name="interface" type="s" direction="in"/><arg name="name" type="s" direction="in"/><arg name="value" type="v" direction="in"/></method>'
		.. '<signal name="PropertiesChanged"><arg name="interface" type="s"/><arg name="changed" type="a{sv}"/><arg name="invalidated" type="as"/></signal>')

function M.announce(o)
	--: is(o, Options)
	--: returns()
	local stage = o.stage
	-- track: counts what was played, for "mpris:trackid". sent: what those who listen know of the player's properties, by name.
	local bus, release, is_lost, track, track_of = nil, nil, false, 0, nil
	--: is(bus, Optional(services.Bus)); is(release, Optional(Function({}, {}))); is(is_lost, Boolean); is(track_of, Optional(one_playing.Remote))
	local sent = {} --: is(sent, Map(String, String))
	-- The picture of what track_of plays, and what removes its file.
	local cover_art_url, remove_cover_art = nil, nil --: is(cover_art_url, Optional(String)); is(remove_cover_art, Optional(Function({}, {})))

	local function track_id()
		--: returns(String)
		return "/org/pdog/track/" .. track
	end
	local function root()
		--: returns(List(Named))
		local all = { { name = "CanQuit", value = flag(false) }, { name = "CanRaise", value = flag(false) }, { name = "HasTrackList", value = flag(false) }, { name = "Identity", value = text("Pandora's Glass") },
			{ name = "SupportedUriSchemes", value = texts({ "file" }) }, { name = "SupportedMimeTypes", value = texts({}) } } --: is(all, List(Named))
		return all
	end
	local function metadata(remote)
		--: is(remote, Optional(one_playing.Remote))
		--: returns(Value)
		local all = {} --: is(all, List(Named))
		if not remote then
			all[1] = { name = "mpris:trackid", value = object_path(NO_TRACK) }
			return dictionary(all)
		end
		local about, length, url = remote.about(), remote.length(), o.url_of(remote.at)
		local title, artist, album = about.title, about.artist, about.album
		all[#all + 1] = { name = "mpris:trackid", value = object_path(track_id()) }
		if length > 0 then all[#all + 1] = { name = "mpris:length", value = whole(floor(length * US)) } end
		all[#all + 1] = { name = "xesam:title", value = text(title and title ~= "" and wire.is_text(title) and title or remote.name) }
		if artist and artist ~= "" then all[#all + 1] = { name = "xesam:artist", value = texts({ artist }) } end
		if album and album ~= "" then all[#all + 1] = { name = "xesam:album", value = text(album) } end
		if url then all[#all + 1] = { name = "xesam:url", value = text(url) } end
		local announced_cover_art_url = remote == track_of and cover_art_url
		if announced_cover_art_url then all[#all + 1] = { name = "mpris:artUrl", value = text(announced_cover_art_url) } end
		return dictionary(all)
	end
	local function player()
		--: returns(List(Named))
		local remote = stage.remote()
		local state = remote and remote.state()
		local speed, has, has_file_to_step_to = state and state.speed or 1, remote ~= nil, remote and remote.has_file_to_step_to
		-- Minimum and maximum are the rate itself: a rate can't be set from here, and Rate has to be within them.
		local all = { { name = "PlaybackStatus", value = text(state and (state.is_playing and "Playing" or not state.is_playback_stopped and "Paused") or "Stopped") }, { name = "Rate", value = real(speed) },
			{ name = "Metadata", value = metadata(remote) }, { name = "Volume", value = real(state and not state.is_muted and state.volume or 0) },
			{ name = "Position", value = whole(state and floor(max(0, state.position) * US) or 0) }, { name = "MinimumRate", value = real(speed) }, { name = "MaximumRate", value = real(speed) },
			{ name = "CanGoNext", value = flag(has_file_to_step_to ~= nil and has_file_to_step_to(1)) }, { name = "CanGoPrevious", value = flag(has_file_to_step_to ~= nil and has_file_to_step_to(-1)) },
			{ name = "CanPlay", value = flag(has) }, { name = "CanPause", value = flag(has) }, { name = "CanSeek", value = flag(remote ~= nil and remote.length() > 0) },
			{ name = "CanControl", value = flag(true) } } --: is(all, List(Named))
		return all
	end
	local function described_node()
		--: returns(String)
		local out = {} --: is(out, List(String))
		for _, one in ipairs(root()) do out[#out + 1] = property_of(one, false) end
		local own = {} --: is(own, List(String))
		for _, one in ipairs(player()) do own[#own + 1] = property_of(one, one.name == "Volume" or one.name == "Rate") end
		return HEAD .. "<node>" .. STANDARD .. described(ROOT, '<method name="Raise"/><method name="Quit"/>' .. table.concat(out)) .. described(PLAYER, PLAYER_METHODS .. table.concat(own)) .. "</node>"
	end

	local function go(remote, at)
		--: is(remote, one_playing.Remote); is(at, Number)
		--: returns()
		local length, step = remote.length(), remote.step
		-- "Seek": beyond the end is as Next.
		if length > 0 and at > length then
			if step then step(1) else remote.go(length) end
			return
		end
		remote.go(max(0, at))
	end
	local function set(call, remote)
		--: is(call, connections.Call); is(remote, Optional(one_playing.Remote))
		--: returns()
		local interface, name, signature = call.body:s(), call.body:s(), call.body:g()
		if interface ~= PLAYER or name ~= "Volume" and name ~= "Rate" then return call.refuse(ERROR .. "PropertyReadOnly", "it can't be set") end
		if signature ~= "d" then return call.refuse(ERROR .. "InvalidArgs", "not a number") end
		local value = call.body:d()
		-- "Rate": a value that isn't allowed is ignored.
		if name == "Volume" and remote and value == value then remote.set_volume(max(0, math.min(1, value))) end
		call.reply("", function() end)
	end
	local function serve(call)
		local head = call.message
		local interface, member, path, remote = head.interface, head.member, head.path or "", stage.remote()
		local function done() call.reply("", function() end) end
		if interface == "org.freedesktop.DBus.Peer" and member == "Ping" then return done() end
		if member == "Introspect" and (interface == nil or interface == "org.freedesktop.DBus.Introspectable") then
			local below = ABOVE[path]
			local xml = path == PATH and described_node() or below and HEAD .. '<node><node name="' .. below .. '"/></node>' or nil
			if not xml then return call.refuse(ERROR .. "UnknownObject", "no such object") end
			local found = xml
			return call.reply("s", function(to) to:s(found) end)
		end
		if path ~= PATH then return call.refuse(ERROR .. "UnknownObject", "no such object") end
		if interface == PROPERTIES and member == "Set" then return set(call, remote) end
		if interface == PROPERTIES and (member == "Get" or member == "GetAll") then
			local which = call.body:s()
			local all = which == ROOT and root() or which == PLAYER and player() or nil
			if not all then return call.refuse(ERROR .. "UnknownInterface", "no such interface") end
			local known = all
			if member == "GetAll" then return call.reply("a{sv}", function(to) write_all(to, known) end) end
			local name = call.body:s()
			for _, one in ipairs(known) do
				if one.name == name then
					return call.reply("v", function(to)
						to:g(one.value.signature)
						one.value.write(to)
					end)
				end
			end
			return call.refuse(ERROR .. "UnknownProperty", "no such property")
		end
		-- Raise and Quit do nothing, as CanRaise and CanQuit say.
		if interface == ROOT and (member == "Raise" or member == "Quit") then return done() end
		if interface ~= PLAYER and interface ~= nil then return call.refuse(ERROR .. "UnknownInterface", "no such interface") end
		if member == "Seek" or member == "SetPosition" then
			local id = member == "SetPosition" and call.body:o() or nil
			local value = call.body:x()
			local us = type(value) == "number" and value or 0
			if remote and member == "Seek" then go(remote, remote.state().position + us / US) end
			-- "SetPosition": ignored for a track that isn't the current one any more, and for a position outside of it.
			if remote and id == track_id() and us >= 0 and (remote.length() <= 0 or us / US <= remote.length()) then remote.go(us / US) end
			return done()
		end
		if member == "OpenUri" then return call.refuse(ERROR .. "NotSupported", "not supported") end
		if member ~= "Next" and member ~= "Previous" and member ~= "Pause" and member ~= "PlayPause" and member ~= "Stop" and member ~= "Play" then
			return call.refuse(ERROR .. "UnknownMethod", "no such method")
		end
		if remote then
			local step, is_playing = remote.step, remote.state().is_playing
			if member == "Next" and step then step(1) end
			if member == "Previous" and step then step(-1) end
			if member == "Pause" or member == "PlayPause" and is_playing then remote.pause() end
			if member == "Play" or member == "PlayPause" and not is_playing then remote.play() end
			if member == "Stop" then remote.stop() end
		end
		done()
	end
	--: is(serve, connections.Serve)

	-- Notes what the properties are now, and gives those that those who listen don't know yet. Position is never told: "Seeked" says when it jumps.
	local function changes()
		--: returns(List(Named))
		local changed = {} --: is(changed, List(Named))
		for _, one in ipairs(player()) do
			if one.name ~= "Position" and sent[one.name] ~= one.value.text then
				sent[one.name] = one.value.text
				changed[#changed + 1] = one
			end
		end
		return changed
	end
	local function take_name(on)
		--: is(on, services.Bus)
		--: returns()
		release = on.offer(NAME, serve, function(problem)
			-- Whatever else went wrong, there is nothing to do about it.
			if not problem or problem.discriminator ~= "not_now" or bus ~= on or not release then return end
			release = on.offer(NAME .. ".instance" .. o.instance(), serve, function() end)
		end)
		changes()
	end
	local is_waiting, was_sought = false, false
	local schedule_settle_after_cover_art = nil --: is(schedule_settle_after_cover_art, Optional(Function({}, {})))
	local function drop_cover_art()
		--: returns()
		local remove_cover_art_file = remove_cover_art
		cover_art_url, remove_cover_art = nil, nil
		if remove_cover_art_file then remove_cover_art_file() end
	end
	local function request_cover_art(remote)
		--: is(remote, one_playing.Remote)
		--: returns()
		o.provide_cover_art(remote.at, function(url, remove_cover_art_file)
			if track_of ~= remote then return remove_cover_art_file() end
			cover_art_url, remove_cover_art = url, remove_cover_art_file
			local settle_after_cover_art = schedule_settle_after_cover_art
			if settle_after_cover_art then settle_after_cover_art() end
		end)
	end
	local function settle()
		local is_seek = was_sought
		is_waiting, was_sought = false, false
		local remote = stage.remote()
		local is_new = remote ~= track_of
		if is_new then
			track, track_of = track + (remote and 1 or 0), remote
			drop_cover_art()
		end
		local on = bus
		if remote and is_new and (not on or is_lost) then
			local new = o.bus()
			bus, is_lost, release, on = new, false, nil, new
			new.state(function(what)
				if what == "lost" and bus == new then is_lost = true end
			end)
		end
		if not on or is_lost then return end
		local give_up = release
		if not remote then
			if give_up then give_up() end
			release = nil
			return
		end
		if is_new then request_cover_art(remote) end
		if not give_up then return take_name(on) end
		local changed = changes()
		if #changed > 0 then
			on.signal(PATH, PROPERTIES, "PropertiesChanged", "sa{sv}as", function(to)
				to:s(PLAYER)
				write_all(to, changed)
				wire.write_items(to, 4, {}, function(writer, one) writer:s(one) end)
			end)
		end
		if is_seek then
			local at = floor(max(0, remote.state().position) * US)
			on.signal(PATH, PLAYER, "Seeked", "x", function(to) to:x(at) end)
		end
	end
	local function schedule_settle()
		--: returns()
		if is_waiting or not bus and not stage.remote() then return end
		is_waiting = true
		o.soon(settle)
	end
	schedule_settle_after_cover_art = schedule_settle
	stage.watch(function(is_seek)
		was_sought = was_sought or is_seek
		schedule_settle()
	end)
end

return M
