-- Plays the audio files of a list where they are, without a window of their own: one at a time for each view, which goes on while the person does something else there.
--
--   playing_here.new(around, voices, host, stage) -> Playing
--     stage: pdog.exclusive_playback's: a file that begins here ends what plays in another view, and a window that opens the file takes it over
--     voices: what plays a file: FFmpeg and the sound server in a window (pdog.sound_voices), the browser's <audio> in a page (browser_client.audio_element_player)
--       first_volume(): of a file that never played, from 0 to 1. after(): "stop", "next" or "repeat": what follows a file that came to its end
--       display(): what moves with the sound in the bar (Display); show(kind): keeps another kind as the setting
--       open(thing, wanted, hear, told): told(voice, "") stands at wanted.at, or told(nil, why). hear(): something about the voice may be different
--     host: the list. thing(key): the item, or nil if it isn't there any more. order(): what is shown, in the shown order. redraw(key): its row shows something else.
--       chosen(): the keys of the selection
--   Playing:
--     control(key), progress(key): what the row of this item has, as pdog.list_view's Feed takes them; nil: nothing
--     toolbars(), actions(), label(id): as way.View has them, for as long as something plays, is paused, or has ended without anything following it: the bar then
--       has the file at its start until another one plays or the bar is closed.
--       It has the same when the desktop's controls stopped it (pdog.exclusive_playback's Remote.stop())
--     on_list_order_changed(): what is shown, or its order, may be different
--     close(): the view is gone
--   Voice: about(): what the file says of itself, as video.video_reader's; nil: nothing is known. look(): the sound that is heard now (Look), or nil while there is none. peaks(): the waveform of the whole file as far as it's known, for the timeline; hear() when there is more. times in seconds. go(at, is_dragged): as video.video_player's. length(): 0 until it's known. problem(): why it can't go on, as a reason for people; nil: it can
--
-- Where a file stands and how loud it is are kept as its own window keeps them (pdog.viewers.video's Kept), so the window goes on from there.
local changes = require("object_store.change_tracking")
local invoking = require("actions.action")
local json = require("web.json")
local kinds = require("files.file_categories")
local list_view = require("pdog.list_view")
local moving_levels = require("pdog.audio_level_animation")
local each_frame = require("pdog.animation_frames")
local one_playing = require("pdog.exclusive_playback")
local thing = require("pdog.resource")
local toolbars = require("ui.toolbar")
local values = require("web.json_validation")
local way = require("pdog.viewer")

local M = {}

--: local Json = json.Json
--: local Look = moving_levels.AudioAnalysis
--: local Display = moving_levels.Display
local Voice = {} --: is_interface(Voice)
function Voice.play()
	--: returns()
end
function Voice.pause()
	--: returns()
end
function Voice.seek(position_seconds, is_still_dragging)
	--: is(position_seconds, Number); is(is_still_dragging, Boolean)
	--: returns()
end
function Voice.set_volume(playback_volume)
	--: is(playback_volume, Number)
	--: returns()
end
function Voice.close()
	--: returns()
end
function Voice.is_playing()
	--: returns(Boolean)
end
function Voice.has_playback_ended()
	--: returns(Boolean)
end
function Voice.get_position_seconds()
	--: returns(Number)
end
function Voice.length()
	--: returns(Number)
end
function Voice.problem()
	--: returns(Optional(String))
end
function Voice.read_audio_analysis()
	--: returns(Optional(Look))
end
function Voice.peaks()
	--: returns(Optional(toolbars.Waveform))
end
Voice.about = {} --: is_interface_field(Voice.about, Optional(Function({}, { Map(String, String) })))
--: Wanted = {
--:   start_seconds = Number,
--:   volume = Number,
--:   speed = Number,
--: }
local Voices = {} --: is_interface(Voices)
function Voices.first_volume()
	--: returns(Number)
end
function Voices.get_end_action()
	--: returns(String)
end
function Voices.display()
	--: returns(Display)
end
function Voices.set_visualization_type(visualization_type)
	--: is(visualization_type, String)
	--: returns()
end
function Voices.open(audio_resource, playback_start_settings, on_playback_change, on_voice_opened)
	--: is(audio_resource, thing.Resource); is(playback_start_settings, Wanted); is(on_playback_change, Function({}, {})); is(on_voice_opened, Function({ Optional(Voice), String }, {}))
	--: returns()
end
local Host = {} --: is_interface(Host)
function Host.thing(list_row_key)
	--: is(list_row_key, String)
	--: returns(Optional(thing.Resource))
end
function Host.order()
	--: returns(list_view.Order)
end
function Host.redraw(list_row_key)
	--: is(list_row_key, String)
	--: returns()
end
function Host.chosen()
	--: returns(List(String))
end
--: Playing = {
--:   is_inline_media_playing = Function({}, { Boolean }),
--:   control = Function({ String }, { Optional(list_view.RowControl) }),
--:   progress = Function({ String }, { Optional(list_view.RowProgress) }),
--:   on_list_order_changed = Function({}, {}),
--:   toolbars = Function({}, { List(toolbars.Toolbar) }),
--:   actions = Function({}, { List(invoking.Action) }),
--:   label = Function({ String }, { Optional(String) }),
--:   close = Function({}, {}),
--: }
-- The one that plays or is paused. at: the file's address when it began. fields: what was kept of it before, with what a window of it has more.
-- voice: nil until the file is open. is_wanted: it plays once it is. is_ended: it's stopped: it came to its end and nothing followed, or was stopped from outside. dragged: where the person holds it while dragging; the voice goes there when they let go, as sound has
-- nothing to show on the way. A stopped one is still in the bar, at its start, and its row is a plain one.
--: Current = {
--:   key = String,
--:   at = String,
--:   name = String,
--:   fields = Map(String, Json),
--:   position = Number,
--:   volume = Number,
--:   is_muted = Boolean,
--:   speed = Number,
--:   voice = Optional(Voice),
--:   dragged = Optional(Number),
--:   is_wanted = Boolean,
--:   is_ended = Boolean,
--:   said = String,
--:   kept_ms = Number,
--:   holder = Optional(one_playing.Holder),
--:   told = Optional(one_playing.Told),
--: }

-- The position is kept this often while a file plays (ms), as pdog.viewers.video does.
local KEEP = 30000
-- A position is drawn again when it has moved by one part in so many of the file: half a pixel on a timeline of 1000.
local FINEST = 2000
-- How wide what moves with the sound is in the bar (logical pixels).
local WIDE = 96


local floor, max, min = math.floor, math.max, math.min

local function clock(seconds)
	--: is(seconds, Number)
	--: returns(String)
	local whole = floor(max(0, seconds))
	local minutes = floor(whole / 60) % 60
	if whole >= 3600 then return ("%d:%02d:%02d"):format(floor(whole / 3600), minutes, whole % 60) end
	return ("%d:%02d"):format(minutes, whole % 60)
end
local function percent(part)
	--: is(part, Number)
	--: returns(String)
	return floor(part * 100 + 0.5) .. " %"
end

function M.is_sound(name)
	--: is(name, String)
	--: returns(Boolean)
	return kinds.category_id_from_file_name(name) == "audio"
end

function M.new(around, voices, host, stage)
	--: is(around, way.ViewerContext); is(voices, Voices); is(host, Host); is(stage, one_playing.Stage)
	--: returns(Playing)
	local noted, current, is_closed = changes.create_change_log(), nil, false --: is(current, Optional(Current)); is(is_closed, Boolean)

	local function keep(now)
		--: is(now, Current)
		--: returns()
		local write, voice = around.keep_view, now.voice
		if voice then now.position = voice.has_playback_ended() and 0 or voice.get_position_seconds() end
		if not write then return end
		local fields = {} --: is(fields, Map(String, Json))
		for name, one in pairs(now.fields) do fields[name] = one end
		fields.at, fields.volume, fields.is_muted, fields.speed = now.position, now.volume, now.is_muted, now.speed
		-- A window of it needs to know which audio track it has: the first.
		if fields.sound == nil then fields.sound = 0 end
		now.fields = fields
		write(now.at, { discriminator = "object", fields = fields })
	end
	-- Tells the controls outside the app's windows (the stage's Remote) that something about the file is different.
	local function tell(now, is_seek)
		--: is(now, Current); is(is_seek, Boolean)
		--: returns()
		local told = now.told
		if told then told.changed(is_seek) end
	end
	local remote_of = nil --: is(remote_of, Optional(Function({ Current, one_playing.Holder }, { one_playing.Remote })))
	local function stop()
		local now = current
		if not now then return end
		keep(now)
		current = nil
		local voice, holder, told = now.voice, now.holder, now.told
		if holder then stage.leave(holder) end
		if told then told.leave() end
		if voice then voice.close() end
		noted:record_change("now")
		host.redraw(now.key)
	end
	local step = nil --: is(step, Optional(Function({ Number, String }, { Boolean })))
	local function hear()
		local now = current
		local voice = now and now.voice
		if not now or not voice then return end
		if not host.thing(now.key) then return stop() end
		local problem = voice.problem()
		if problem then
			stop()
			return around.show_message("Can't play “" .. now.name .. "”: " .. problem .. ".")
		end
		local is_over = voice.has_playback_ended()
		local said = ("%s %s %d %d"):format(tostring((voice.is_playing())), tostring(is_over), floor(voice.get_position_seconds() * 4), floor(voice.length()))
		if said == now.said then return end
		local was_over = now.said:find("^%a+ true") ~= nil
		now.said = said
		noted:record_change("now")
		host.redraw(now.key)
		tell(now, false)
		if is_over and not was_over then
			local after = voices.get_end_action()
			if after == "repeat" then return voice.play() end
			if after == "next" and step and step(1, "playing") then return end
			now.is_ended = true
			return keep(now)
		end
		local time = around.now_ms()
		if voice.is_playing() and time - now.kept_ms > KEEP then
			now.kept_ms = time
			keep(now)
		end
	end
	-- state: "playing", "paused" or "stopped".
	local function start(key, state)
		--: is(key, String); is(state, String)
		--: returns()
		local one = host.thing(key)
		if not one or is_closed then return end
		stop()
		local keep_before = around.kept_view
		local before = keep_before and keep_before(one.address) or nil
		local fields = type(before) == "table" and before.discriminator == "object" and before.fields or {} --: is(fields, Map(String, Json))
		local function number(name, least, most, usual)
			--: is(name, String); is(least, Number); is(most, Number); is(usual, Number)
			--: returns(Number)
			local n = fields[name]
			return type(n) == "number" and n >= least and n <= most and n or usual
		end
		local now = { key = key, at = one.address, name = one.name, fields = fields, position = number("at", 0, math.huge, 0), volume = number("volume", 0, 1, voices.first_volume()), is_muted = fields.is_muted == true,
			speed = number("speed", 0.25, 4, 1), voice = nil, dragged = nil, is_wanted = state == "playing", is_ended = state == "stopped", said = "", kept_ms = around.now_ms(), holder = nil, told = nil } --: is(now, Current)
		if now.is_ended then now.position = 0 end
		local holder = { at = one.address, state = function()
			local voice = now.voice
			local position, is_playing = now.position, now.is_wanted
			if voice then position, is_playing = voice.has_playback_ended() and 0 or voice.get_position_seconds(), voice.is_playing() end
			return { position = position, volume = now.volume, is_muted = now.is_muted, speed = now.speed, is_playing = is_playing, is_playback_stopped = now.is_ended and not is_playing }
		end, stop = stop, look = function()
			local voice = now.voice
			return voice and voice.read_audio_analysis() or nil
		end } --: is(holder, one_playing.Holder)
		now.holder = holder
		current = now
		stage.begin(holder)
		local remote = remote_of
		now.told = remote and stage.announce(remote(now, holder)) or nil
		noted:record_change("now")
		host.redraw(key)
		voices.open(one, { start_seconds = now.position, volume = now.is_muted and 0 or now.volume, speed = now.speed }, hear, function(voice, why)
			if current ~= now then
				if voice then voice.close() end
				return
			end
			if not voice then
				current = nil
				local told = now.told
				if told then told.leave() end
				noted:record_change("now")
				host.redraw(key)
				return around.show_message("Can't play “" .. now.name .. "”: " .. why .. ".")
			end
			now.voice = voice
			if now.is_wanted then
				voice.play()
			elseif now.is_ended then
				voice.seek(0, false)
			end
			hear()
		end)
	end
	local function toggle(key)
		--: is(key, String)
		--: returns()
		local now = current
		if not now or now.key ~= key then return start(key, "playing") end
		local voice = now.voice
		if not voice then
			now.is_wanted = not now.is_wanted
			if now.is_wanted then now.is_ended = false end
		elseif voice.is_playing() then
			voice.pause()
			keep(now)
		else
			now.is_ended = false
			voice.play()
		end
		noted:record_change("now")
		host.redraw(key)
		tell(now, false)
	end
	-- The next audio file in the shown order, or the one before: by rows, so as far as other files are between them. The list keeps track of which are audio files
	-- (list_view's is_next_or_previous_target), as this is asked for with every change that the desktop is told of.
	local function find_audio_file_key(by)
		--: is(by, Number)
		--: returns(Optional(String))
		local now = current
		return now and host.order().find_next_or_previous_target_key(now.key, by) or nil
	end
	step = function(by, state)
		local key = find_audio_file_key(by)
		if not key then return false end
		start(key, state)
		return true
	end
	-- What Space is about: the audio file that is chosen, or else the one that plays.
	local function target()
		--: returns(Optional(String))
		for _, key in ipairs(host.chosen()) do if M.is_sound(key) then return key end end
		return current and current.key
	end
	local function is_playing(now)
		--: is(now, Current)
		--: returns(Boolean)
		local voice = now.voice
		if voice then return voice.is_playing() end
		return now.is_wanted
	end
	local function set_volume(now, to, is_final)
		--: is(now, Current); is(to, Number); is(is_final, Boolean)
		--: returns()
		now.volume, now.is_muted = max(0, min(1, to)), false
		local voice = now.voice
		if voice then voice.set_volume(now.volume) end
		noted:record_change("now")
		tell(now, false)
		if is_final then keep(now) end
	end
	local function mute()
		local now = current
		if not now then return end
		now.is_muted = not now.is_muted
		local voice = now.voice
		if voice then voice.set_volume(now.is_muted and 0 or now.volume) end
		noted:record_change("now")
		tell(now, false)
		keep(now)
	end

	local moving = moving_levels.new({ timers = around.timers, now_ms = around.now_ms, display = voices.display, read_audio_analysis = function()
		local now = current
		local voice = now and now.voice
		return voice and voice.read_audio_analysis() or nil
	end, sounds = function()
		local now = current
		return now ~= nil and is_playing(now)
	end, on_values_changed = function() noted:record_change("levels") end })
	local function show_next()
		local after = moving_levels.next_kind(voices.display().visualization_type)
		voices.set_visualization_type(after)
		noted:record_change("now")
		around.show_message("Visualization: " .. (moving_levels.NAMES[after] or after))
	end

	local function label(id)
		--: is(id, String)
		--: returns(Optional(String))
		noted:record_read("now")
		local now = current
		if id == "play_pause" then
			local key = target()
			return key and now and now.key == key and is_playing(now) and "Pause" or "Play"
		end
		if id == "mute" and now and now.is_muted then return "Unmute" end
		return nil
	end
	local function button(id, sign, text, least)
		--: is(id, String); is(sign, String); is(text, String); is(least, Optional(Number))
		--: returns(toolbars.ToolbarButton)
		local key = around.key(id)
		local new = { discriminator = "button", id = id, icon_name = sign, label = key and text .. " (" .. key .. ")" or text, min_toolbar_width_px = least } --: is(new, toolbars.ToolbarButton)
		return new
	end
	local function position(now)
		--: is(now, Current)
		--: returns(Number)
		local voice = now.voice
		return now.dragged or now.is_ended and 0 or voice and voice.get_position_seconds() or now.position
	end
	local function length(now)
		--: is(now, Current)
		--: returns(Number)
		local voice = now.voice
		return voice and voice.length() or 0
	end
	local function seek(now, share, is_dragged)
		--: is(now, Current); is(share, Number); is(is_dragged, Boolean)
		--: returns()
		local voice, whole = now.voice, length(now)
		if not voice or whole <= 0 then return end
		local at = max(0, min(1, share)) * whole
		now.dragged = is_dragged and at or nil
		if not is_dragged then
			now.is_ended = false
			voice.seek(at, false)
		end
		noted:record_change("now")
		host.redraw(now.key)
		if not is_dragged then
			keep(now)
			tell(now, true)
		end
	end
	local function stop_playback_at_start(now)
		--: is(now, Current)
		--: returns()
		now.is_wanted, now.is_ended, now.position, now.dragged = false, true, 0, nil
		local voice = now.voice
		if voice then
			voice.pause()
			voice.seek(0, false)
		end
		keep(now)
		noted:record_change("now")
		host.redraw(now.key)
		tell(now, true)
	end
	remote_of = function(now, holder)
		local function set_playing(is_on)
			--: is(is_on, Boolean)
			--: returns()
			if current == now and is_playing(now) ~= is_on then toggle(now.key) end
		end
		local new = { at = now.at, name = now.name, state = holder.state, length = function() return length(now) end, about = function()
			local voice = now.voice
			local about = voice and voice.about
			return about and about() or {}
		end, play = function() set_playing(true) end, pause = function() set_playing(false) end, go = function(at)
			local whole = length(now)
			if current == now and whole > 0 then seek(now, at / whole, false) end
		end, set_volume = function(volume) if current == now then set_volume(now, volume, true) end end, stop = function() if current == now then stop_playback_at_start(now) end end,
			step = function(by)
				local go = step
				return current == now and go ~= nil and go(by, is_playing(now) and "playing" or now.is_ended and "stopped" or "paused")
			end, has_file_to_step_to = function(by) return current == now and find_audio_file_key(by) ~= nil end } --: is(new, one_playing.Remote)
		return new
	end
	-- Where the file is, for what draws it for each frame (ui.toolbar's `live`): while it plays, "position" is written for the screen's next frame, or as much later
	-- as it takes to move by a FINEST of the whole.
	local next_frame = each_frame.new(around.timers, function() noted:record_change("position") end)
	local function share_now()
		--: returns(Number)
		noted:record_read("now")
		noted:record_read("position")
		local now = current
		local whole = now and length(now) or 0
		if not now or whole <= 0 then return 0 end
		if is_playing(now) and not now.dragged then next_frame(whole * 1000 / FINEST) end
		return min(1, position(now) / whole)
	end
	local timeline = { discriminator = "slider", id = "timeline", label = "Position", get_live_value = share_now, get_value = function()
		local now = current
		return now and length(now) > 0 and min(1, position(now) / length(now)) or 0
	end, get_value_text = function()
		local now = current
		return clock(now and position(now) or 0)
	end, set_value = function(value, is_dragged)
		local now = current
		if now then seek(now, value, is_dragged) end
	end, get_tip = function(value)
		local now = current
		return { text = clock(value * (now and length(now) or 0)), image = nil }
	end, get_waveform = function()
		local voice = current and current.voice
		return voice and voice.peaks() or nil
	end } --: is(timeline, toolbars.ToolbarSlider)
	local volume = { discriminator = "slider", id = "volume", label = "Volume", width_px = 72, get_value = function()
		local now = current
		return now and not now.is_muted and now.volume or 0
	end, get_value_text = function()
		local now = current
		return percent(now and not now.is_muted and now.volume or 0)
	end, set_value = function(value, is_dragged)
		local now = current
		if now then set_volume(now, value, not is_dragged) end
	end, get_tip = function(value) return { text = percent(value), image = nil } end, min_toolbar_width_px = 330 } --: is(volume, toolbars.ToolbarSlider)
	-- Only what draws them reads "levels" (ui.toolbar's `levels`), so nothing else is made anew with them.
	local function levels_now()
		-- "now": after a pause nothing moves, until it plays again.
		noted:record_read("now")
		noted:record_read("levels")
		return moving.values()
	end
	local bar = { id = "player", label = "Player", is_idle_hidden = function() return false end, list_items = function()
		noted:record_read("now")
		local now = current
		if not now then return {} end
		local whole = clock(length(now))
		local out = { button("play_pause", is_playing(now) and "pause" or "play", is_playing(now) and "Pause" or "Play", nil), button("previous_audio", "step_back", around.label("previous_audio"), 440),
			button("next_audio", "step_forward", around.label("next_audio"), 440), timeline,
			{ discriminator = "text", id = "time", text = clock(position(now)) .. " / " .. whole, widest_text = whole:gsub("%d", "0") .. " / " .. whole:gsub("%d", "0") },
			button("mute", (now.is_muted or now.volume == 0) and "no_sound" or "sound", now.is_muted and "Unmute" or around.label("mute"), nil), volume,
			{ discriminator = "text", id = "name", text = now.name, widest_text = now.name, min_toolbar_width_px = 640 }, button("close_player", "close", around.label("close_player"), nil) } --: is(out, List(toolbars.ToolbarItem))
		-- A click on what moves plays or pauses, as in the file's own window; the button beside it goes to the next kind, also from none.
		local kind = voices.display().visualization_type
		if kind ~= "none" then
			table.insert(out, #out - 1, { discriminator = "levels", id = "levels", action_id = "play_pause", label = is_playing(now) and "Pause" or "Play", visualization_type = kind, width_px = WIDE, get_values = levels_now, min_toolbar_width_px = 600 })
		end
		table.insert(out, #out - 1, button("next_visualization", "levels", around.label("next_visualization"), 560))
		return out
	end } --: is(bar, toolbars.Toolbar)
	local function actions()
		--: returns(List(invoking.Action))
		noted:record_read("now")
		local out = {} --: is(out, List(invoking.Action))
		local function add(id, run)
			--: is(id, String); is(run, Function({}, {}))
			--: returns()
			out[#out + 1] = { id = id, required_parameters = {}, run = function(_, context)
				run()
				context.finish()
			end }
		end
		local key = target()
		if key then add("play_pause", function() toggle(key) end) end
		if not current then return out end
		add("mute", mute)
		add("close_player", stop)
		add("next_visualization", show_next)
		add("previous_audio", function() if step and not step(-1, "playing") then around.show_message("No previous audio file") end end)
		add("next_audio", function() if step and not step(1, "playing") then around.show_message("No next audio file") end end)
		return out
	end

	local own = { is_inline_media_playing = function()
		local now = current
		return now ~= nil and is_playing(now)
	end, control = function(key)
		if not M.is_sound(key) then return nil end
		noted:record_read("now")
		local now = current
		local is_here = now ~= nil and now.key == key and not now.is_ended
		local is_on = now ~= nil and is_here and is_playing(now)
		return { sign = is_on and "pause" or "play", label = is_on and "Pause" or "Play", is_on = is_here, is_going = is_on, press = function() toggle(key) end }
	end, progress = function(key)
		local now = current
		if not now or now.key ~= key or now.is_ended then return nil end
		local whole = length(now)
		local voice = now.voice
		return { share = whole > 0 and min(1, position(now) / whole) or 0, seek = function(share, is_dragged) seek(now, share, is_dragged) end, wave = voice and voice.peaks() or nil, live = share_now }
	end, toolbars = function()
		noted:record_read("now")
		return current and { bar } or {}
	end, actions = actions, label = label, on_list_order_changed = function()
		local now = current
		if now then tell(now, false) end
	end, close = function()
		stop()
		is_closed = true
	end } --: is(own, Playing)
	return own
end

M.Voice, M.Voices, M.Host = Voice, Voices, Host
return M
