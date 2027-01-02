-- One thing plays in the whole app at a time among those that say so here: the audio files that folders play (pdog.inline_playback), and
-- those in windows of their own (pdog.viewers.video), but no videos. Whatever begins stops the one before: a folder's ends, a window's is paused,
-- and a window that opens the file that plays takes it over where it is (pdog.viewers.video).
--
--   one_playing.new() -> Stage
--     begin(holder): the holder before is told to stop, and this one is the holder
--     leave(holder): it stopped by itself
--     hand(at) -> where the thing at that address is, if the holder plays it, which is stopped then; or nil
--     announce(remote) -> Told: something can be controlled from outside the app's windows (pdog.mpris): a folder's file, and an audio or video file's own window,
--       which plays beside whatever else does. Told.changed(is_seek): something about it is different; is_seek: its position jumped. Told.leave(): it's gone
--     remote() -> the one that such controls are about: the one that was announced or began to play last; nil: none
--     watch(heard) -> stop: heard(is_seek) whenever remote() gives another one, or something about it changed, until stop()
--     sounds(is_it): whether the holder plays now, and is_it(its address). look(is_it) -> its sound as it's heard now (pdog.audio_level_animation' Look), for another view of
--       the same thing, such as a side preview beside the folder that plays it; nil: it isn't the holder's, or nothing is heard. One file has an address in each folder view
--       that reaches it, so the caller says which addresses are its thing's
--     pause_all() -> resume: pauses every announced one that plays. resume() plays those of them that are still there and don't play
--   Holder: at: the address of what it plays. state(): where it is. stop(): also called when it's paused or over, and does nothing then. look(): as its voice's or player's; nil: it has none
--   Remote: at, name: the file's. state(): as a Holder's. length(): seconds, 0: unknown. about(): what the file says of itself, by lower-case names such as "title" and "artist"
--     play(), pause(), go(seconds), set_volume(from 0 to 1). stop(): it stays announced, stopped, and play() then begins at its start
--     step(by) -> whether there was a file to go to, 1: the next, -1: the one before; that one is playing, paused or stopped as this one was. has_file_to_step_to(by): whether there is one.
--       Both nil: there are no others. Told.changed() when what has_file_to_step_to gives may be different
local moving_levels = require("pdog.audio_level_animation")

local M = {}

-- position: seconds. volume: from 0 to 1, as it is when not muted. is_playback_stopped: it doesn't play and would play from its beginning (MPRIS's "Stopped"); nil: no.
--: Handed = {
--:   position = Number,
--:   volume = Number,
--:   is_muted = Boolean,
--:   speed = Number,
--:   is_playing = Boolean,
--:   is_playback_stopped = Optional(Boolean),
--: }
local Holder = {} --: is_interface(Holder)
Holder.at = {} --: is_interface_field(Holder.at, String)
function Holder.state()
	--: returns(Handed)
end
function Holder.stop()
	--: returns()
end
Holder.look = {} --: is_interface_field(Holder.look, Optional(Function({}, { Optional(moving_levels.AudioAnalysis) })))
local Remote = {} --: is_interface(Remote)
Remote.at = {} --: is_interface_field(Remote.at, String)
Remote.name = {} --: is_interface_field(Remote.name, String)
function Remote.state()
	--: returns(Handed)
end
function Remote.length()
	--: returns(Number)
end
function Remote.about()
	--: returns(Map(String, String))
end
function Remote.play()
	--: returns()
end
function Remote.pause()
	--: returns()
end
function Remote.go(position_seconds)
	--: is(position_seconds, Number)
	--: returns()
end
function Remote.set_volume(volume_from_0_to_1)
	--: is(volume_from_0_to_1, Number)
	--: returns()
end
function Remote.stop()
	--: returns()
end
Remote.step = {} --: is_interface_field(Remote.step, Optional(Function({ Number }, { Boolean })))
Remote.has_file_to_step_to = {} --: is_interface_field(Remote.has_file_to_step_to, Optional(Function({ Number }, { Boolean })))
--: Told = {
--:   changed = Function({ Boolean }, {}),
--:   leave = Function({}, {}),
--: }
--: Stage = {
--:   begin = Function({ Holder }, {}),
--:   leave = Function({ Holder }, {}),
--:   hand = Function({ String }, { Optional(Handed) }),
--:   announce = Function({ Remote }, { Told }),
--:   remote = Function({}, { Optional(Remote) }),
--:   watch = Function({ Function({ Boolean }, {}) }, { Function({}, {}) }),
--:   sounds = Function({ Function({ String }, { Boolean }) }, { Boolean }),
--:   look = Function({ Function({ String }, { Boolean }) }, { Optional(moving_levels.AudioAnalysis) }),
--:   pause_all = Function({}, { Function({}, {}) }),
--: }

function M.new()
	--: returns(Stage)
	local holder = nil --: is(holder, Optional(Holder))
	-- Those announced; the last is the one that controls are about. plays: whether each played when it last said something; nil: it left.
	local remotes, plays, watchers = {}, {}, {} --: is(remotes, List(Remote)); is(plays, Map(Remote, Boolean)); is(watchers, List(Function({ Boolean }, {})))
	local function tell(is_seek)
		--: is(is_seek, Boolean)
		--: returns()
		for _, heard in ipairs(watchers) do heard(is_seek) end
	end
	local function take_out(one)
		--: is(one, Remote)
		--: returns(Boolean)
		for i, each in ipairs(remotes) do
			if each == one then
				table.remove(remotes, i)
				return true
			end
		end
		return false
	end
	local own = { begin = function(new)
		local before = holder
		holder = new
		if before and before ~= new then before.stop() end
	end, leave = function(one)
		if holder == one then holder = nil end
	end, hand = function(at)
		local now = holder
		if not now or now.at ~= at then return nil end
		local state = now.state()
		holder = nil
		now.stop()
		return state
	end, announce = function(one)
		-- One that doesn't play, such as a window that was restored, doesn't take the controls from the one that has them.
		local is_playing = one.state().is_playing
		table.insert(remotes, is_playing and #remotes + 1 or 1, one)
		plays[one] = is_playing
		if remotes[#remotes] == one then tell(false) end
		local told = { changed = function(is_seek)
			local played = plays[one]
			if played == nil then return end
			local is_playing = one.state().is_playing
			if is_playing and not played and remotes[#remotes] ~= one and take_out(one) then remotes[#remotes + 1] = one end
			plays[one] = is_playing
			if remotes[#remotes] == one then tell(is_seek) end
		end, leave = function()
			local was_last = remotes[#remotes] == one
			plays[one] = nil
			if take_out(one) and was_last then tell(false) end
		end } --: is(told, Told)
		return told
	end, remote = function() return remotes[#remotes] end, watch = function(heard)
		watchers[#watchers + 1] = heard
		return function()
			for i, each in ipairs(watchers) do
				if each == heard then
					table.remove(watchers, i)
					return
				end
			end
		end
	end, sounds = function(is_it)
		local now = holder
		return now ~= nil and is_it(now.at) and now.state().is_playing
	end, look = function(is_it)
		local now = holder
		local look = now and is_it(now.at) and now.look or nil
		return look and look() or nil
	end, pause_all = function()
		local paused = {} --: is(paused, List(Remote))
		for _, one in ipairs(remotes) do if one.state().is_playing then paused[#paused + 1] = one end end
		for _, one in ipairs(paused) do one.pause() end
		return function()
			for _, one in ipairs(paused) do if plays[one] ~= nil and not one.state().is_playing then one.play() end end
		end
	end } --: is(own, Stage)
	return own
end

return M
