-- Plays videos, and audio files. docs/media.md, "The video viewer", has the reasons.
--
--   film({ open, play, small, path_of, beside, memory, takes_planes }) -> a Way
--     open, play: linux.system's open_film and play_film. small(from, side, told): told(a frame of the video, at most `side` device pixels large, or nil)
--     takes_planes: video.video_player's
--     path_of(at): pdog.disk's. beside(path): the subtitle files for this video
--     facts(at, told): told(video.container_metadata' Facts of the file there), or told(nil); nil: nothing is said about the video
--     volumes: nil: a video begins as loud as it is. first(): the volume of one that is opened for the first time; master(): what everything is multiplied by; both from 0 to 1.
--       set_master(volume), set_first(volume): write the settings
--     display(), show(kind): the settings of what moves with the sound of an audio file (pdog.audio_level_animation' Display), and writes its kind; nil: nothing moves
--     stage: pdog.exclusive_playback's; nil: none. A file that plays in a folder goes on in the window that opens it, where it is
--     shared(around, playing): called when a view is open, with what another view of the file in the same window does with what plays here (pdog.viewers.spectrogram's Playing); nil: there is none
local changes = require("object_store.change_tracking")
local choosers = require("ui.chooser")
local controls = require("ui.control")
local display_list = require("draw.display_list")
local film_facts = require("video.container_metadata")
local films = require("video.video_reader")
local media_source = require("video.media_source")
local invoking = require("actions.action")
local json = require("web.json")
local languages = require("text.language")
local lines_drawn = require("video.subtitle_renderer")
local memories = require("bind.memory")
local moving_levels = require("pdog.audio_level_animation")
local each_frame = require("pdog.animation_frames")
local on_plane = require("pdog.zoomable_viewer")
local one_playing = require("pdog.exclusive_playback")
local pixel_images = require("draw.pixel_image")
local player_look = require("pdog.player_spectrum")
local players = require("video.video_player")
local recognized = require("pdog.content_detection")
local results = require("results")
local shown = require("ui.window_renderer")
local timers = require("ui.timer")
local toolbars = require("ui.toolbar")
local turned = require("video.frame_rotation")
local values = require("web.json_validation")
local way = require("pdog.viewer")
local sound_peaks = require("pdog.sound_peaks")
local spectrograms = require("pdog.viewers.spectrogram")
local kinds = require("files.file_categories")

--: local Json = json.Json
--: Options = {
--:   open = Function({ media_source.MediaSource, films.VideoOpenedCallback }, {}),
--:   play = Function({ films.OpenVideo, Optional(players.PlayerOptions) }, { players.Player }),
--:   small = Function({ media_source.MediaSource, Number, Function({ Optional(pixel_images.PixelImage) }, {}) }, {}),
--:   path_of = Function({ String }, { Optional(String) }),
--:   beside = Function({ String }, { List(Beside) }),
--:   facts = Optional(Function({ String, Function({ Optional(film_facts.ContainerMetadata) }, {}) }, {})),
--:   volumes = Optional(Volumes),
--:   memory = memories.Memory,
--:   takes_planes = Optional(Function({}, { Boolean })),
--:   stage = Optional(one_playing.Stage),
--:   display = Optional(Function({}, { moving_levels.Display })),
--:   show = Optional(Function({ String }, {})),
--:   peaks_of = Optional(Function({ String, Optional(Function({}, {})) }, { Optional(films.WaveformPeaks), Boolean })),
--:   wave_color = Optional(Function({}, { Number })),
--:   peaks = Optional(Function({ String, Number, Optional(Function({}, {})) }, { Optional(toolbars.Waveform) })),
--:   shared = Optional(Function({ way.ViewerContext, spectrograms.Playing }, { Function({}, {}) })),
--: }
--: is_data_type(Options)
local Volumes = {} --: is_interface(Volumes)
function Volumes.first()
	--: returns(Number)
end
function Volumes.master()
	--: returns(Number)
end
function Volumes.set_master(master_volume)
	--: is(master_volume, Number)
	--: returns()
end
function Volumes.set_first(initial_volume)
	--: is(initial_volume, Number)
	--: returns()
end

--: Named = { title = String, language = String }
--: extends(films.SoundTrackInfo, Named); extends(films.SubtitleTrackInfo, Named)
-- tag: what its name has between that of the film and the ending, such as "en".
--: Beside = { path = String, name = String, tag = String }
-- id: "own 2" for the second one in the film, or "file NAME" for one beside it.
--: Text = { id = String, label = String, n = Number, path = Optional(String) }
-- What is kept after a restart. sound: 0 for the first one. text: "" for none; nil: nobody has chosen one
--: Kept = { at = Number, volume = Number, is_muted = Boolean, speed = Number, sound = Number, text = Optional(String) }

-- How long before it's visible a frame is drawn, as the compositor doesn't say (ms).
local SEEN = 10
-- After the size has changed, this long without another change before FFmpeg is asked for pictures of that size; and how long something new can remain undrawn before the window counts as hidden (ms).
local SETTLED, HIDDEN = 150, 1000
-- Volume, and seeking with keys that are held down: after this time without another key, the exact picture is shown (ms).
local LOUDER, HELD = 0.05, 250
-- The position is saved this often while the film plays (ms).
local KEEP = 30000
-- The pixels of so many drawn pictures, and the last one, stay as they are.
local DRAWN = 3
-- The picture at the pointer on the timeline: its largest sides (logical pixels), and how long its process stays when the pointer has left (ms).
local TIP_W, TIP_H, TIP_STAYS = 176, 132, 3000
-- Seconds.
local SHORT, USUAL, LONG = 1, 5, 10
local SPEEDS = { 0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 3, 4 }
-- More pixels than this are only drawn by the program: those of 7680x4320.
local MOST = 7680 * 4320
-- Of a file with sound alone (logical pixels).
local PLAIN_W, PLAIN_H = 360, 72
-- An audio file without a cover that shows what moves with its sound (logical pixels), and the share of a cover's height that it takes at the bottom.
local LEVELS_W, LEVELS_H, OVER_COVER = 480, 160, 0.3
-- As pdog.inline_playback's.
local FINEST = 2000
-- The color of a waveform on a tile where nothing says the look's: a gray that is seen on light and on dark (0xAARRGGBB).
local WAVE = 0xCC666C76

local floor, max, min = math.floor, math.max, math.min

local function clock(seconds)
	--: is(seconds, Number)
	--: returns(String)
	local whole = floor(max(0, seconds))
	local minutes = floor(whole / 60) % 60
	if whole >= 3600 then return ("%d:%02d:%02d"):format(floor(whole / 3600), minutes, whole % 60) end
	return ("%d:%02d"):format(minutes, whole % 60)
end
local function speed_text(speed)
	--: is(speed, Number)
	--: returns(String)
	return ("%g×"):format(speed)
end
local function percent(part)
	--: is(part, Number)
	--: returns(String)
	return floor(part * 100 + 0.5) .. " %"
end

-- Of a track with sound or subtitles; nil: the file doesn't say.
local function name_of(one)
	--: is(one, Named)
	--: returns(Optional(String))
	local language, title = languages.get_english_name(one.language), one.title
	if not language or title:lower():find(language:lower(), 1, true) then return title ~= "" and title or language end
	return title ~= "" and language .. " – " .. title or language
end

local function kept_of(saved)
	--: is(saved, Optional(Json))
	--: returns(Optional(Kept))
	local worked, kept = pcall(function()
		local f = values.expect_fields(saved)
		local text = f.text
		local out = { at = values.expect_number(f.at), volume = values.expect_number(f.volume), is_muted = values.expect_boolean(f.is_muted), speed = values.expect_number(f.speed), sound = values.expect_number(f.sound), text = type(text) == "string" and text or nil } --: is(out, Kept)
		if not (out.at >= 0 and out.volume >= 0 and out.volume <= 1 and out.speed >= 0.25 and out.speed <= 4 and out.sound >= 0 and out.sound % 1 == 0) then return nil end
		return out
	end)
	if not worked then kept = nil end
	return kept
end

-- The film in its window. paint: draws it
local Large = {}
Large.__index = Large
--: Paint = Function({ display_list.DisplayList, Number, Number, controls.Box, Number }, {})

function Large:draw(list, w, h, seen, scale)
	--: is(list, display_list.DisplayList); is(w, Number); is(h, Number); is(seen, controls.Box); is(scale, Number)
	--: returns()
	self.paint(list, w, h, seen, scale)
end
--: extends(Large, shown.LargeImage)

return function(o)
	--: is(o, Options)
	local function open(around, told)
		--: is(around, way.ViewerContext); is(told, Function({ Optional(way.View) }, {}))
		--: returns()
		around.begins(function(begins)
			-- Some picture formats use the containers of films.
			if begins.discriminator ~= "done" or not recognized.is(begins.value, "film") or recognized.is(begins.value, "picture") then return told(nil) end
			local noted, all, now_ms, last_kept = changes.create_change_log(), around.kept:get_timer_queue(), around.now_ms, kept_of(around.saved_state)
			-- Without it, the user has just opened the film, and it plays.
			local volumes = o.volumes
			local state = last_kept or { at = 0, volume = volumes and volumes.first() or 1, is_muted = false, speed = 1, sound = 0, text = nil } --: is(state, Kept)
			local plays = last_kept == nil and not around.starts_still
			-- It played in the window that it was moved here from.
			if around.goes_on then
				local worked, was_playing = pcall(function() return values.expect_fields(around.saved_state).is_playing == true end)
				if worked and was_playing then plays = true end
			end
			local stage = o.stage
			local handed = stage and not around.starts_still and stage.hand(around.get_address()) or nil
			if handed then
				state, plays = { at = handed.position, volume = handed.volume, is_muted = handed.is_muted, speed = handed.speed, sound = state.sound, text = state.text }, handed.is_playing
			end
			local film, player, trouble, gone, is_closed = nil, nil, nil, nil, false
			--: is(film, Optional(films.OpenVideo)); is(player, Optional(players.Player)); is(trouble, Optional(String)); is(gone, Optional(String)); is(is_closed, Boolean)
			local texts, others = {}, {} --: is(texts, List(Text)); is(others, List(films.OpenVideo))
			local placed = on_plane.new(around, "film", nil)

			local function from()
				--: returns(media_source.MediaSource)
				return { path = o.path_of(around.get_address()), bytes = nil }
			end
			-- A file that isn't on the disk is read as a whole.
			local function open_film(done)
				--: is(done, films.VideoOpenedCallback)
				--: returns()
				local given = from() --: is(given, media_source.MediaSource)
				if given.path then return o.open(given, done) end
				around.read(function(content)
					if content.discriminator ~= "done" then return done(nil, results.error_message_from_result(content)) end
					o.open({ path = nil, bytes = content.value }, done)
				end)
			end

			-- What is seen --------------------------------------------------------------------------------------

			-- image: what is drawn of `picture`, or the cover. lines: the subtitles. waits_since: when something new was there that isn't drawn yet
			local picture, image, lines, waits_since = nil, nil, {}, nil
			--: is(picture, Optional(films.VideoFrame)); is(image, Optional(pixel_images.PixelImage)); is(lines, List(films.DecodedSubtitleLine)); is(waits_since, Optional(Number))
			-- The pixels of the last pictures that were drawn. A window can draw its last list again while it makes the next one, and so can a magnifier that shows it.
			local drawn = {} --: is(drawn, List(memories.UInt32s))
			local seen_changes, state_text, kept_at, scale_now = changes.create_change_log(), "", 0, 1
			-- What moves with the sound of a file without video: alone in the window (shows_levels), or over the lower part of its cover.
			local look, shows_levels, display = nil, false, o.display --: is(look, Optional(Function({}, { Optional(moving_levels.AudioAnalysis) })))
			-- Whether it played when hear() last looked: what moves is only made when it's drawn, so it's drawn when playing begins.
			local was_playing = false
			-- The same file may play elsewhere, as in the folder beside its side preview: then what moves here is of that sound. There it has another address.
			local function is_this(at)
				--: is(at, String)
				--: returns(Boolean)
				local here = around.get_address()
				if at == here then return true end
				local path = o.path_of(at)
				return path ~= nil and path == o.path_of(here)
			end
			local moving = display and moving_levels.new({ timers = all, now_ms = now_ms, display = display, read_audio_analysis = function()
				local own = look
				return own and own() or stage and stage.look(is_this) or nil
			end, sounds = function() return player ~= nil and player.is_playing or stage ~= nil and stage.sounds(is_this) end, on_values_changed = function() seen_changes:record_change("") end }) or nil
			-- Drawn when it begins or ends there, as nothing here says so.
			local sounds_elsewhere = false
			local stop_watching = stage and moving and stage.watch(function()
				local sounds = stage.sounds(is_this)
				if sounds == sounds_elsewhere then return end
				sounds_elsewhere = sounds
				seen_changes:record_change("")
			end) or nil
			-- As it's seen: the film's own size, turned.
			local wide, high = 1, 1
			-- Whether an audio file without a cover shows what moves, by the setting as it is now: the window is the small one with the name while the kind is none.
			local function settle_levels()
				local own = film
				local shows = own ~= nil and not own.video_track and own.cover_image_size == nil and own.sound_tracks[1] ~= nil and display ~= nil and display().visualization_type ~= "none"
				if shows == shows_levels then return end
				shows_levels = shows
				if shows then wide, high = LEVELS_W, LEVELS_H end
				noted:record_change("")
				seen_changes:record_change("")
			end
			local function position()
				--: returns(Number)
				local now = player
				if not now then return state.at end
				local _, at = now:get_current_frame(SEEN)
				return at
			end
			-- What the container says: the length where the library knows none, as of a WebM that was recorded, and what is said about the film.
			local facts = nil --: is(facts, Optional(film_facts.ContainerMetadata))
			-- What the controls outside the app's windows are told (the stage's Remote), once it can play.
			local remote_told = nil --: is(remote_told, Optional(one_playing.Told))
			local function tell_remote(is_seek)
				--: is(is_seek, Boolean)
				--: returns()
				local told = remote_told
				if told then told.changed(is_seek) end
			end
			local announce_remote = nil --: is(announce_remote, Optional(Function({}, {})))
			local function length()
				--: returns(Number)
				return film and (film.duration_seconds or facts and facts.duration_seconds) or 0
			end
			-- Something may be different: what is seen, or what the controls say.
			local function hear()
				local now, own = player, film
				if not now or not own then return end
				settle_levels()
				local new, at = now:get_current_frame(SEEN)
				local new_lines, time = now:get_subtitle_lines(SEEN), now_ms()
				if new and new ~= picture or new_lines ~= lines then
					if new and new ~= picture then
						picture, image = new, new
						local degrees = own.video_track and own.video_track.rotation_degrees_clockwise or 0
						if degrees ~= 0 and not new.planes then image = turned(function(count) return own:allocate_pixels(count) end, new, degrees) own:recycle_pixels(new.pixels) end
					end
					lines = new_lines
					seen_changes:record_change("")
					waits_since = waits_since or time
				end
				if waits_since and time - waits_since > HIDDEN then now:set_visible(false) end
				if not now.is_playing then drawn = { drawn[#drawn] } end
				if now.is_playing ~= was_playing then
					was_playing = now.is_playing
					if shows_levels or own.cover_image_size then seen_changes:record_change("") end
				end
				local text = ("%s %s %d %s"):format(tostring(now.is_playing), tostring(now.has_playback_ended), floor(at * 4), now.error_message or "")
				if text ~= state_text then
					state_text = text
					noted:record_change("now")
					tell_remote(false)
				end
				if now.is_playing and time - kept_at > KEEP then
					kept_at = time
					around.on_state_changed()
				end
			end

			-- A file without video plays on the stage; a video goes on beside whatever plays there.
			local holder = { at = around.get_address(), state = function()
				local now = player
				return { position = position(), volume = state.volume, is_muted = state.is_muted, speed = state.speed, is_playing = now ~= nil and now.is_playing }
			end, stop = function()
				local now = player
				if not now or not now.is_playing then return end
				now:pause()
				hear()
				noted:record_change("now")
				around.on_state_changed()
			end, look = function()
				local own = look
				return own and own() or nil
			end } --: is(holder, one_playing.Holder)
			local function play(now)
				--: is(now, players.Player)
				--: returns()
				if stage and film and not film.video_track then
					holder.at = around.get_address()
					stage.begin(holder)
				end
				now:play()
			end

			local size, size_timer = nil, nil --: is(size, Optional(films.FrameSize)); is(size_timer, Optional(timers.Timer))
			local function read_text(id)
				--: is(id, String)
				local now, chosen = player, nil --: is(chosen, Optional(Text))
				if not now then return end
				for _, one in ipairs(texts) do if one.id == id then chosen = one end end
				if not chosen then return now:select_subtitle_track(nil) end
				local n, path = chosen.n, chosen.path
				if not path then return now:select_subtitle_track(n) end
				o.open({ path = path, bytes = nil }, function(other, why)
					if other then
						if is_closed or player ~= now then return other:close() end
						others[#others + 1] = other
						if state.text == id and other.subtitle_tracks[1] then now:select_subtitle_track(1, other) end
						return
					end
					around.show_message("Can't read “" .. (path:match("[^/]*$") or path) .. "”: " .. (why or ""))
				end)
			end
			local function begin()
				local own = film
				if not own or player then return end
				if not own.video_track and not own.sound_tracks[1] then return end
				local wanted = { start_seconds = state.at, volume = state.is_muted and 0 or state.volume, speed = state.speed, sound_track_number = own.sound_tracks[state.sound + 1] and state.sound + 1 or nil, frame_size = own.video_track and size or nil, subtitle_track_number = nil, can_accept_planes = o.takes_planes } --: is(wanted, players.PlayerOptions)
				local new = o.play(own, wanted)
				player, new.on_display_changed = new, hear
				look = player_look(new)
				local text = state.text
				if text and text ~= "" then read_text(text) end
				if plays then play(new) end
				plays = false
				noted:record_change("now")
				local announce = announce_remote
				if announce then announce() end
			end
			local function cover_at(new)
				--: is(new, films.FrameSize)
				--: returns()
				local own = film
				if not own or own.video_track or not own.cover_image_size then return end
				own:read_cover_image(new, function(cover)
					image = cover or image
					seen_changes:record_change("")
				end)
			end
			-- Has FFmpeg make the pictures as large as they are shown.
			local function fit(w, h, seen, scale)
				--: is(w, Number); is(h, Number); is(seen, controls.Box); is(scale, Number)
				--: returns()
				local to_w, to_h = max(1, floor(w * scale + 0.5)), max(1, floor(h * scale + 0.5))
				local is_part = seen.width < w - 1 or seen.height < h - 1
				if to_w * to_h > (is_part and wide * high or MOST) then to_w, to_h = wide, high end
				local own = film and film.video_track
				if own and own.rotation_degrees_clockwise % 180 ~= 0 then to_w, to_h = to_h, to_w end
				local before = size
				if before and before.width == to_w and before.height == to_h then return end
				local new = { width = to_w, height = to_h } --: is(new, films.FrameSize)
				size = new
				if not before then
					cover_at(new)
					return begin()
				end
				local waiting = size_timer
				if waiting then all:cancel_timer(waiting) end
				size_timer = all:schedule_after(SETTLED, function()
					size_timer = nil
					if player and film and film.video_track then player:set_frame_size(size) end
					cover_at(new)
				end)
			end
			local function paint(list, w, h, seen, scale)
				--: is(list, display_list.DisplayList); is(w, Number); is(h, Number); is(seen, controls.Box); is(scale, Number)
				if w <= 0 or h <= 0 then return end
				scale_now, waits_since = scale, nil
				fit(w, h, seen, scale)
				if player then player:set_visible(true) end
				local one = image
				local planes = picture and one == picture and picture.planes or nil
				local coming = planes and player and player:find_likely_next_frame() or nil
				if planes then
					list:shape({ x = 0, y = 0, width = w, height = h }, { discriminator = "video_frame", planes = planes, next_planes = coming and coming.planes, x = 0, y = 0, width = w, height = h })
				elseif one then
					if one.width == floor(w * scale + 0.5) and one.height == floor(h * scale + 0.5) then list:image(one, 0, 0, w, h, picture ~= nil and not picture.has_alpha)
					else list:shape({ x = 0, y = 0, width = w, height = h }, { discriminator = "image", image = one, x = 0, y = 0, width = w, height = h }) end
				end
				if one and one.pixels ~= drawn[#drawn] then drawn[#drawn + 1] = one.pixels end
				local oldest = #drawn > DRAWN and table.remove(drawn, 1)
				if oldest and film then film:recycle_pixels(oldest) end
				local own = film
				if moving and display and own and not own.video_track and display().visualization_type ~= "none" then
					local colors, top = around.get_theme("film", around.resource).opaque, one and h * (1 - OVER_COVER) or 0
					-- Also without a cover: alone in its window it would be the ink on whatever is behind the window, which can't be seen on something as dark.
					list:fill(0, top, w, h - top, colors.background_color)
					toolbars.draw_sound_levels(list, 8, top + 8, w - 16, h - top - 16, display().visualization_type, colors.text_color, colors.border_color, moving.values(), 0)
				end
				if #lines > 0 then lines_drawn.draw_subtitles(list, lines, { x = max(0, seen.x), y = max(0, seen.y), width = min(w, seen.width), height = min(h, seen.height), get_text_style = function(letters) return around.person.get_text_style(letters) end }) end
			end
			--: is(paint, Paint)
			local large = setmetatable({ changes = seen_changes, paint = paint }, Large)

			-- What is done with it --------------------------------------------------------------------------------

			local function changed()
				hear()
				noted:record_change("now")
				noted:record_change("settings")
				around.on_state_changed()
				tell_remote(false)
			end
			local function close_film()
				local now, own = player, film
				if stage then stage.leave(holder) end
				if now then now:close() end
				if own then own:close() end
				for _, each in ipairs(others) do each:close() end
				film, player, others = nil, nil, {}
			end
			local held, was_sought = nil, -math.huge --: is(held, Optional(timers.Timer)); is(was_sought, Number)
			local function go_to(at)
				--: is(at, Number)
				--: returns()
				local now = player
				if not now then return end
				at = max(0, min(length() > 0 and length() or at, at))
				local time, waiting = now_ms(), held
				if waiting then all:cancel_timer(waiting) end
				held = nil
				if time - was_sought < HELD then
					now:scrub_to(at)
					held = all:schedule_after(HELD, function()
						held = nil
						if player == now then
							now:seek(position())
							changed()
						end
					end)
				else now:seek(at) end
				was_sought = time
				changed()
				tell_remote(true)
			end
			local function set_volume(to, is_final)
				--: is(to, Number); is(is_final, Boolean)
				--: returns()
				state.volume, state.is_muted = max(0, min(1, to)), false
				if player then player:set_volume(state.volume) end
				noted:record_change("now")
				tell_remote(false)
				if is_final then around.on_state_changed() end
			end
			announce_remote = function()
				if remote_told or not stage then return end
				-- By the desktop's controls: at its start after that, it's stopped rather than paused.
				local was_stopped_by_desktop = false
				local function set_playing(is_on)
					--: is(is_on, Boolean)
					--: returns()
					local now = player
					if not now or now.is_playing == is_on then return end
					if is_on then play(now) else now:pause() end
					changed()
				end
				local remote = { at = around.get_address(), name = around.resource.name, state = function()
					local now = player
					local is_playing = now ~= nil and now.is_playing
					local is_playback_stopped = not is_playing and (now ~= nil and now.has_playback_ended or was_stopped_by_desktop and position() == 0)
					return { position = position(), volume = state.volume, is_muted = state.is_muted, speed = state.speed, is_playing = is_playing, is_playback_stopped = is_playback_stopped }
				end, length = length, about = function()
					local own = film
					return own and own.metadata_tags or {}
				end, play = function() set_playing(true) end, pause = function() set_playing(false) end, go = go_to, set_volume = function(volume) set_volume(volume, true) end,
					stop = function()
						was_stopped_by_desktop = true
						set_playing(false)
						go_to(0)
					end } --: is(remote, one_playing.Remote)
				remote_told = stage.announce(remote)
			end
			local function set_speed(to)
				--: is(to, Number)
				--: returns()
				state.speed = max(0.25, min(4, to))
				if player then player:set_speed(state.speed) end
				changed()
			end
			local function set_sound(n)
				--: is(n, Number)
				--: returns()
				state.sound = n
				if player then player:select_sound_track(n + 1) end
				changed()
			end
			local function set_text(id)
				--: is(id, String)
				--: returns()
				state.text = id
				read_text(id)
				changed()
			end
			-- The next speed of SPEEDS.
			local function next_speed(is_faster)
				--: is(is_faster, Boolean)
				--: returns()
				local now, to = state.speed, state.speed
				for _, one in ipairs(SPEEDS) do
					if is_faster and one > now + 0.001 then to = one break end
					if not is_faster and one < now - 0.001 then to = one end
				end
				set_speed(to)
			end
			local function sound_label(n)
				--: is(n, Number)
				--: returns(String)
				local one = film and film.sound_tracks[n + 1]
				return one and name_of(one) or "Track " .. n + 1
			end
			local function text_label(id)
				--: is(id, String)
				--: returns(String)
				for _, one in ipairs(texts) do if one.id == id then return one.label end end
				return "Off"
			end

			-- The picture at the pointer on the timeline --------------------------------------------------------------

			local is_dragging, tip_film, is_tip_opening, tip_image, tip_at, tip_asked, tip_timer = false, nil, false, nil, nil, nil, nil
			--: is(tip_film, Optional(films.OpenVideo)); is(tip_image, Optional(pixel_images.PixelImage)); is(tip_at, Optional(Number)); is(tip_asked, Optional(Number)); is(tip_timer, Optional(timers.Timer))
			local function ask_tip()
				local at, own = tip_at, tip_film
				local about = own and own.video_track
				if not at or tip_asked or is_closed then return end
				if not own then
					if is_tip_opening then return end
					is_tip_opening = true
					return open_film(function(new)
						is_tip_opening = false
						if is_closed and new then return new:close() end
						tip_film = new
						if new then ask_tip() end
					end)
				end
				if not about then return end
				tip_asked = at
				local w, h = about.width, about.height
				local most_w, most_h = TIP_W, TIP_H
				if about.rotation_degrees_clockwise % 180 ~= 0 then most_w, most_h = most_h, most_w end
				local by = min(most_w / w, most_h / h) * scale_now
				local output_size = { width = max(1, floor(w * by + 0.5)), height = max(1, floor(h * by + 0.5)) } --: is(output_size, films.FrameSize)
				own:read_key_frame_at_or_before(at, { output_size = output_size, can_return_planes = false }, function(new)
					tip_asked = nil
					if new then tip_image = about.rotation_degrees_clockwise ~= 0 and turned(o.memory.UInt32s, new, about.rotation_degrees_clockwise) or new end
					noted:record_change("tip")
					if tip_at and tip_at ~= at then ask_tip() end
				end)
			end
			local function tip(value)
				--: is(value, Number)
				--: returns(toolbars.SliderTip)
				noted:record_read("tip")
				local at = value * length()
				if is_dragging or not film or not film.video_track then return { text = clock(at), image = nil } end
				local waiting = tip_timer
				if waiting then all:cancel_timer(waiting) end
				tip_timer = nil
				if tip_at ~= at then
					tip_at = at
					ask_tip()
				end
				return { text = clock(at), image = tip_image }
			end
			local function leave_tip()
				tip_at, tip_image = nil, nil
				local waiting = tip_timer
				if waiting then all:cancel_timer(waiting) end
				tip_timer = all:schedule_after(TIP_STAYS, function()
					tip_timer = nil
					if tip_film then tip_film:stop_idle_processes() end
				end)
			end

			-- Controls ----------------------------------------------------------------------------------------------

			local function sign_label(id, label)
				--: is(id, String); is(label, String)
				--: returns(String)
				local key = around.key(id)
				return key and label .. " (" .. key .. ")" or label
			end
			local function label(id)
				--: is(id, String)
				--: returns(Optional(String))
				if id == "play_pause" and player then return player.is_playing and "Pause" or player.has_playback_ended and "Play again" or "Play" end
				if id == "mute" and state.is_muted then return "Unmute" end
				return nil
			end
			local function button(id, sign, least)
				--: is(id, String); is(sign, String); is(least, Optional(Number))
				--: returns(toolbars.ToolbarButton)
				local new = { discriminator = "button", id = id, icon_name = sign, label = sign_label(id, label(id) or around.label(id)), min_toolbar_width_px = least } --: is(new, toolbars.ToolbarButton)
				return new
			end
			-- As pdog.inline_playback's share_now.
			local next_frame = each_frame.new(all, function() noted:record_change("position") end)
			local function share_now()
				--: returns(Number)
				noted:record_read("now")
				noted:record_read("position")
				local whole, now = length(), player
				if whole <= 0 then return 0 end
				if now and now.is_playing and not is_dragging then next_frame(whole * 1000 / FINEST) end
				return min(1, position() / whole)
			end
			local timeline = { discriminator = "slider", id = "timeline", label = "Position", get_live_value = share_now, get_value = function() return length() > 0 and min(1, position() / length()) or 0 end, get_value_text = function() return clock(position()) end,
				set_value = function(value, is_dragged)
					local now = player
					if not now or length() <= 0 then return end
					is_dragging = is_dragged
					if is_dragged then now:scrub_to(value * length()) else now:seek(value * length()) end
					noted:record_change("position")
					if is_dragged then hear() else changed() end
				end, get_tip = tip, on_pointer_leave = leave_tip, get_waveform = function()
					-- Of an audio file: a video's timeline shows its frames.
					local path = o.peaks and film and not film.video_track and o.path_of(around.get_address())
					return path and o.peaks and o.peaks(path, length(), nil) or nil
				end } --: is(timeline, toolbars.ToolbarSlider)
			local volume = { discriminator = "slider", id = "volume", label = "Volume", width_px = 72, get_value = function() return state.is_muted and 0 or state.volume end, get_value_text = function() return percent(state.is_muted and 0 or state.volume) end,
				set_value = function(value, is_dragged) set_volume(value, not is_dragged) end, get_tip = function(value) return { text = percent(value), image = nil } end, min_toolbar_width_px = 330 } --: is(volume, toolbars.ToolbarSlider)
			local bar = { id = "player", label = "Player", is_idle_hidden = function() return player ~= nil and player.is_playing and film ~= nil and film.video_track ~= nil end, list_items = function()
				noted:record_read("now")
				local now, own = player, film
				if not now or not own then return {} end
				local out = { button("play_pause", now.is_playing and "pause" or now.has_playback_ended and "again" or "play") } --: is(out, List(toolbars.ToolbarItem))
				if own.video_track then out[2], out[3] = button("previous_picture", "step_back", 440), button("next_picture", "step_forward", 440) end
				out[#out + 1] = timeline
				local whole = clock(length())
				out[#out + 1] = { discriminator = "text", id = "time", text = clock(position()) .. " / " .. whole, widest_text = whole:gsub("%d", "0") .. " / " .. whole:gsub("%d", "0") }
				if own.sound_tracks[1] then
					out[#out + 1] = button("mute", (state.is_muted or state.volume == 0) and "no_sound" or "sound")
					out[#out + 1] = volume
				end
				-- Shown from the same width as the volume, below PLAIN_W: the row is as wide as the window, which is PLAIN_W wide while the kind is none, and the button is what leaves that kind.
				if not own.video_track and own.sound_tracks[1] and display and o.show then out[#out + 1] = button("next_visualization", "levels", 330) end
				return out
			end } --: is(bar, toolbars.Toolbar)
			local function chooser(id, says, choices, pick)
				--: is(id, String); is(says, Optional(String)); is(choices, List(choosers.ChooserChoice)); is(pick, Function({ String }, {}))
				--: returns(choosers.Chooser)
				local new = { id = id, label = around.label(id), get_value_text = function() return says end, is_always_visible = function() return false end, clear_value = nil, text_field = nil, list_groups = function() return { { label = "", discriminator = "one", choices = choices } } end, select_choice = pick } --: is(new, choosers.Chooser)
				return new
			end
			local function settings()
				--: returns(List(choosers.Chooser))
				noted:record_read("settings")
				noted:record_read("now")
				local own, out = film, {} --: is(out, List(choosers.Chooser))
				if not own or not player then return out end
				local speeds = {} --: is(speeds, List(choosers.ChooserChoice))
				for _, one in ipairs(SPEEDS) do speeds[#speeds + 1] = { id = tostring(one), label = speed_text(one), is_checked = one == state.speed } end
				out[1] = chooser("speed", state.speed ~= 1 and speed_text(state.speed) or nil, speeds, function(id) set_speed(tonumber(id) or 1) end)
				if #own.sound_tracks > 1 then
					local tracks = {} --: is(tracks, List(choosers.ChooserChoice))
					for i in ipairs(own.sound_tracks) do tracks[i] = { id = tostring(i - 1), label = sound_label(i - 1), is_checked = i - 1 == state.sound } end
					out[#out + 1] = chooser("sound_track", sound_label(state.sound), tracks, function(id) set_sound(tonumber(id) or 0) end)
				end
				if texts[1] then
					local current = state.text or ""
					local offered = { { id = "", label = "Off", is_checked = current == "" } } --: is(offered, List(choosers.ChooserChoice))
					for _, one in ipairs(texts) do offered[#offered + 1] = { id = one.id, label = one.label, is_checked = one.id == current } end
					out[#out + 1] = chooser("subtitles", current ~= "" and text_label(current) or nil, offered, set_text)
				end
				return out
			end
			local function actions()
				--: returns(List(invoking.Action))
				noted:record_read("now")
				local now, own, out = player, film, {} --: is(out, List(invoking.Action))
				if not now or not own then return out end
				-- says: what is told, as with a key or the menu nothing else shows it.
				local function add(id, run, says)
					--: is(id, String); is(run, Function({}, {})); is(says, Optional(Function({}, { String })))
					--: returns()
					out[#out + 1] = { id = id, required_parameters = {}, run = function(_, context)
						run()
						if says and context.trigger.input_surface ~= "control" then around.show_message(says()) end
						context.finish()
					end }
				end
				add("play_pause", function()
					if now.is_playing then now:pause() else play(now) end
					changed()
				end)
				local function seek(id, by)
					--: is(id, String); is(by, Number)
					--: returns()
					add(id, function() go_to(position() + by) end)
				end
				seek("back", -USUAL)
				seek("forward", USUAL)
				seek("back_short", -SHORT)
				seek("forward_short", SHORT)
				seek("back_long", -LONG)
				seek("forward_long", LONG)
				add("to_start", function() go_to(0) end)
				if own.video_track then
					local function step(id, by)
						--: is(id, String); is(by, Number)
						--: returns()
						add(id, function()
							now:step_frames(by)
							changed()
						end)
					end
					step("previous_picture", -1)
					step("next_picture", 1)
				end
				local function volume_says()
					--: returns(String)
					return state.is_muted and "Muted" or "Volume: " .. percent(state.volume)
				end
				if own.sound_tracks[1] then
					add("mute", function()
						state.is_muted = not state.is_muted
						now:set_volume(state.is_muted and 0 or state.volume)
						changed()
					end, volume_says)
					add("louder", function() set_volume(state.volume + LOUDER, true) end, volume_says)
					add("quieter", function() set_volume(state.volume - LOUDER, true) end, volume_says)
					local all = volumes
					if all then
						local function master_says()
							--: returns(String)
							return "Master volume: " .. percent(all.master())
						end
						add("master_louder", function() all.set_master(min(1, all.master() + LOUDER)) end, master_says)
						add("master_quieter", function() all.set_master(max(0, all.master() - LOUDER)) end, master_says)
						add("use_as_default_volume", function() all.set_first(state.volume) end, function() return "Default volume: " .. percent(state.volume) end)
					end
				end
				local function speed_says()
					--: returns(String)
					return "Speed: " .. speed_text(state.speed)
				end
				add("faster", function() next_speed(true) end, speed_says)
				local show = o.show
				if display and show and not own.video_track then add("next_visualization", function()
					show(moving_levels.next_kind(display().visualization_type))
					settle_levels()
				end, function() return "Visualization: " .. (moving_levels.NAMES[display().visualization_type] or display().visualization_type) end) end
				add("slower", function() next_speed(false) end, speed_says)
				if state.speed ~= 1 then add("usual_speed", function() set_speed(1) end, speed_says) end
				if #own.sound_tracks > 1 then add("next_sound_track", function() set_sound((state.sound + 1) % #own.sound_tracks) end, function() return "Audio track: " .. sound_label(state.sound) end) end
				if texts[1] then add("next_subtitles", function()
					local at = 0
					for i, one in ipairs(texts) do if one.id == state.text then at = i end end
					local after = texts[at + 1]
					set_text(after and after.id or "")
				end, function() return "Subtitles: " .. text_label(state.text or "") end) end
				return out
			end

			-- Opening ---------------------------------------------------------------------------------------------------

			local function load(done)
				--: is(done, Function({ Optional(String) }, {}))
				--: returns()
				open_film(function(new, why)
					if is_closed then
						if new then new:close() end
						return done(nil)
					end
					close_film()
					film, trouble, size, picture, image, lines, texts = new, nil, nil, nil, nil, {}, {}
					shows_levels = false
					if not new then trouble = why or "it can't be read"
					else
						for i, one in ipairs(new.subtitle_tracks) do
							local text = { id = "own " .. i, label = name_of(one) or "Track " .. i, n = i, path = nil } --: is(text, Text)
							texts[i] = text
						end
						local path = o.path_of(around.get_address())
						for _, one in ipairs(path and o.beside(path) or {}) do
							local language = languages.get_english_name(one.tag)
							local text = { id = "file " .. one.name, label = language and language .. " (separate file)" or one.name, n = 1, path = one.path } --: is(text, Text)
							texts[#texts + 1] = text
							if state.text == nil then state.text = "file " .. one.name end
						end
						local about = new.video_track
						if about then
							wide, high = about.width, about.height
							if about.rotation_degrees_clockwise % 180 ~= 0 then wide, high = high, wide end
						elseif new.cover_image_size then
							-- Its size isn't known before it's read.
							return new:read_cover_image(nil, function(cover)
								if cover then image, wide, high = cover, cover.width, cover.height end
								begin()
								noted:record_change("")
								done(nil)
							end)
						else
							settle_levels()
							begin()
						end
					end
					noted:record_change("")
					noted:record_change("settings")
					seen_changes:record_change("")
					done(trouble)
				end)
			end
			local function has_picture()
				--: returns(Boolean)
				return film ~= nil and (film.video_track ~= nil or image ~= nil or shows_levels)
			end
			local function has_alpha()
				--: returns(Boolean)
				return picture ~= nil and picture.has_alpha
			end
			-- After it was opened again, it can have pictures that it didn't have before.
			local offered, stop_sharing = nil, nil --: is(offered, Optional(way.View)); is(stop_sharing, Optional(Function({}, {})))
			load(function()
				if is_closed then return end
				local path = o.peaks and film and not film.video_track and o.path_of(around.get_address())
				if path and o.peaks then
					o.peaks(path, 0, function()
						if not is_closed then noted:record_change("now") end
					end)
				end
				if o.facts then
					o.facts(around.get_address(), function(found)
						if is_closed then return end
						facts = found
						noted:record_change("")
					end)
				end
				local is_plain = not has_picture()
				local view = { page = function()
					noted:record_read("")
					if has_picture() then return placed.page(wide, high, "nothing", nil) end
					return { title = around.resource.name, style_sheet = around.get_theme("unknown", around.resource).unknown, header_elements = {}, main_element = { discriminator = "text", key = "name", text = around.resource.name } }
				end, size = function(w, h)
					noted:record_read("")
					if not has_picture() then return PLAIN_W, PLAIN_H end
					return placed.size(wide, high, wide, high, w, h)
				end, shape = function()
					noted:record_read("")
					return has_picture() and placed.shape(wide, high) or nil
				end, zoom = (not is_plain or film ~= nil and film.sound_tracks[1] ~= nil and display ~= nil) and placed.zoom or nil, find_large_image = function()
					noted:record_read("")
					return has_picture() and large or nil
				end, about = function()
					noted:record_read("")
					local known = facts
					if not known then return nil end
					local out = {} --: is(out, List(String))
					local seconds, w, h, codec = known.duration_seconds, known.width_px, known.height_px, known.video_codec or known.audio_codec
					if seconds then out[#out + 1] = film_facts.format_duration(seconds) end
					if w and h then out[#out + 1] = w .. " × " .. h end
					if codec then out[#out + 1] = codec end
					return out[1] and table.concat(out, " · ") or nil
				end, toolbars = function() return player and { bar } or {} end, choosers = settings, actions = actions, label = label, get_status_message = function()
					noted:record_read("")
					noted:record_read("now")
					return gone or trouble and "Can't play the file: " .. trouble .. (trouble:find("%.%s*$") and "" or ".") or player and player.error_message and "Some of it can't be played: " .. player.error_message .. (player.error_message:find("%.%s*$") and "" or ".") or nil
				end, serialize_state = function()
					state.at = position()
					-- Near the end, there's nothing left to go on with.
					local fields = { at = player and player.has_playback_ended and 0 or state.at, volume = state.volume, is_muted = state.is_muted, speed = state.speed, sound = state.sound } --: is(fields, Map(String, Json))
					if state.text then fields.text = state.text end
					-- Only for a view that goes on elsewhere (way.Around's goes_on): after a restart nothing plays by itself.
					if player and player.is_playing then fields.is_playing = true end
					return { discriminator = "object", fields = fields }
				end, is_shaped = has_alpha, takes = function() return has_alpha() and {} or nil end, check_for_changes = function()
					around.resource_client.find_resource(around.get_address(), function(found)
						local now = found.discriminator ~= "done" and results.error_message_from_result(found) or nil
						if now == gone or is_closed then return end
						gone = now
						noted:record_change("")
					end)
				end, reload = function(done)
					state.at = position()
					plays = player ~= nil and player.is_playing
					load(function(why)
						local now = offered
						if now then now.is_paper, now.zoom = not has_picture(), has_picture() and placed.zoom or nil end
						done(why)
					end)
				end, close = function(done)
					is_closed = true
					local told = remote_told
					remote_told = nil
					if told then told.leave() end
					if stop_watching then stop_watching() end
					close_film()
					if tip_film then tip_film:close() end
					if stop_sharing then stop_sharing() end
					done()
				end, is_paper = is_plain, closing_would_stop_playback_or_program = function() return player ~= nil and player.is_playing end } --: is(view, way.View)
				offered = view
				local share = o.shared
				if share then
					local playing = { view = view, changes = noted, open = open_film, length = length, position = position, go = go_to, is_playing = function() return player ~= nil and player.is_playing end,
						track = function()
							local own = film
							return own and not own.video_track and own.sound_tracks[state.sound + 1] and state.sound + 1 or nil
						end } --: is(playing, spectrograms.Playing)
					stop_sharing = share(around, playing)
				end
				told(view)
			end)
		end)
	end
	local function small(begins, read, side, told, of)
		--: is(begins, String); is(read, Function({ results.ResultCallback(String) }, {})); is(side, Number); is(told, Function({ Optional(way.Thumbnail) }, {})); is(of, way.ThumbnailRequest)
		--: returns()
		if not recognized.is(begins, "film") then return told(nil) end
		local function got(image)
			--: is(image, Optional(pixel_images.PixelImage))
			--: returns()
			told(image and { picture = image } or nil)
		end
		local path = o.path_of(of.at)
		-- An audio file without a cover is seen as its waveform, once it covers the whole file: of a long file coarsely at first, and then again each time more of it is known.
		local function wave()
			local peaks_of = o.peaks_of
			if not path or not peaks_of or kinds.category_id_from_file_name(of.name) ~= "audio" then return told(nil) end
			local shown, is_told = nil, false --: is(shown, Optional(films.WaveformPeaks))
			local function look(hear)
				--: is(hear, Optional(Function({}, {})))
				--: returns()
				local peaks, is_settled = peaks_of(path, hear)
				if peaks and peaks.covers_whole_track and peaks ~= shown then
					shown, is_told = peaks, true
					told({ picture = sound_peaks.picture(o.memory, peaks, side, side, o.wave_color and o.wave_color() or WAVE), is_shaped = true })
				elseif is_settled and not is_told then
					is_told = true
					told(nil)
				end
			end
			look(function() look(nil) end)
		end
		if path then
			return o.small({ path = path, bytes = nil }, side, function(image)
				if image then got(image) else wave() end
			end)
		end
		read(function(content)
			if content.discriminator ~= "done" then return told(nil) end
			o.small({ path = nil, bytes = content.value }, side, got)
		end)
	end
	local own = { id = "film", supported_type_name = "files.file.File", open = open, create_thumbnail = small, keeps_small = function(begins, name) return recognized.is(begins, "film") and kinds.category_id_from_file_name(name) ~= "audio" end } --: is(own, way.Viewer)
	return own
end
