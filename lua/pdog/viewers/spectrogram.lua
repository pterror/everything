-- An audio file as its spectrogram: another view in the window of pdog.viewers.video (an Other of pdog.viewers.alternative_views), which goes on playing it. The picture is
-- pdog.sound_spectrograms', on a plane like any image (pdog.zoomable_viewer), so zoom and place are the window's. docs/media.md, "The spectrogram", has the reasons.
--
--   spectrograms({ tiles, look }) -> { other, plays, restyle }
--     tiles: pdog.sound_spectrograms' Service. look() -> scale, colors: what the settings say (audio_analysis.spectrogram's)
--     path_of(at) -> the path of a file on a disk, peaks_of: pdog.sound_peaks' Service.of: where the file's waveform met clipping, for the columns that
--       don't have all their samples looked at
--     other: the Other. It's offered for a file with sound and without video
--     plays(around, playing): the film's view in the window with this `around` is open: a Playing. Returns a function to call when that view closes
--     restyle(): look() gives something else
--   Playing: view: the film's View, whose controls and actions this one has, too. changes: "now" is written when it plays, pauses or is somewhere else
--     open(done): another video.video_reader Film of the file. track(): which of its sounds is heard; nil: it has none, or it has video
--     length(), position(): seconds. is_playing(). go(seconds)
--
-- A click goes to that time. The position is a line that is drawn over the tiles, so nothing is made again while it moves; so are the frequencies along the left
-- edge of what is seen and the times along its top (the player's controls lie over its bottom when the window fills the screen), at round values that have room at this zoom. The window's note says the frequency and the time under the pointer.
local changes = require("object_store.change_tracking")
local controls = require("ui.control")
local display_list = require("draw.display_list")
local films = require("video.video_reader")
local invoking = require("actions.action")
local larges = require("image.large_image")
local layouts = require("text.layout")
local on_plane = require("pdog.zoomable_viewer")
local also = require("pdog.viewers.alternative_views")
local scales = require("audio_analysis.spectrogram_axes")
local shown = require("ui.window_renderer")
local sound_spectrograms = require("pdog.sound_spectrograms")
local spectrogram = require("audio_analysis.spectrogram")
local timers = require("ui.timer")
local kinds = require("files.file_categories")
local way = require("pdog.viewer")

local Playing = {} --: is_interface(Playing)
Playing.view = {} --: is_interface_field(Playing.view, way.View)
Playing.changes = {} --: is_interface_field(Playing.changes, changes.ChangeLog)
function Playing.open(on_video_opened)
	--: is(on_video_opened, films.VideoOpenedCallback)
	--: returns()
end
function Playing.track()
	--: returns(Optional(Number))
end
function Playing.length()
	--: returns(Number)
end
function Playing.position()
	--: returns(Number)
end
function Playing.is_playing()
	--: returns(Boolean)
end
function Playing.go(position_seconds)
	--: is(position_seconds, Number)
	--: returns()
end

--: Options = {
--:   tiles = sound_spectrograms.Service,
--:   look = Function({}, { String, String }),
--:   path_of = Function({ String }, { Optional(String) }),
--:   peaks_of = Function({ String, Optional(Function({}, {})) }, { Optional(films.WaveformPeaks), Boolean }),
--:   view_of = Function({}, { Optional(String) }),
--: }
--: is_data_type(Options)
--: Spectrograms = {
--:   other = also.AlternativeView,
--:   plays = Function({ way.ViewerContext, Playing }, { Function({}, {}) }),
--:   restyle = Function({}, {}),
--: }

local AUDIO = { id = "audio", value = "spectrogram", label = "audio" } --: is(AUDIO, also.Kind)

local ceil, max, min = math.ceil, math.max, math.min

-- The position's line is drawn again when it's a device pixel further, but no more often and no more rarely than this (ms).
local SOONEST, LATEST = 16, 250
-- The line, and what is on both sides of it so that it's seen on light colors (logical pixels).
local LINE, EDGE, DARK = 0xFFFFFFFF, 1, 0x99000000
-- The labels: the size of their text, how far two are apart at least along the frequencies and along the time, how long their marks are, and how far below
-- the top the times are, which leaves the marks of clipping free (logical pixels). Their ink is the line's, with a dark halo, so they're read on every color
-- of every map.
local TEXT, APART_HZ, APART_TIME, MARK, BELOW = 11, 28, 72, 5, 9
local HALO = { color = 0xD0000000, width_em = 2 } --: is(HALO, display_list.Halo)
-- So many texts are kept laid out.
local MOST_TEXTS = 200

local Drawn = {}
Drawn.__index = Drawn
--: Paint = Function({ display_list.DisplayList, Number, Number, controls.Box, Number }, {})

function Drawn:draw(list, w, h, seen, scale)
	--: is(list, display_list.DisplayList); is(w, Number); is(h, Number); is(seen, controls.Box); is(scale, Number)
	--: returns()
	self.paint(list, w, h, seen, scale)
end
--: extends(Drawn, shown.LargeImage)

return function(o)
	--: is(o, Options)
	local playing_of = weak_map() --: is(playing_of, Map(way.ViewerContext, Playing))
	local styles = changes.create_change_log()

	local function open(around, told)
		--: is(around, way.ViewerContext); is(told, Function({ Optional(way.View) }, {}))
		--: returns()
		local playing = playing_of[around]
		local track = playing and playing.track()
		if not playing or not track then return told(nil) end
		playing.open(function(film)
			local sound = film and film.sound_tracks[track]
			local seconds = playing.length()
			if sound and not (seconds > 0) then seconds = sound.duration_seconds or 0 end
			if not film or not sound or not (seconds > 0) then
				if film then film:close() end
				return told(nil)
			end
			local all = around.kept:get_timer_queue()
			local of = o.tiles.of(film, track, ceil(seconds * sound.samples_per_second), all)
			local width, height = of.width, of.height
			local seen = changes.create_change_log()
			local placed = nil --: is(placed, Optional(on_plane.OnPlane))
			local function go_to(p)
				--: is(p, controls.PressEvent)
				--: returns()
				local plane = placed and placed.plane
				if not plane then return end
				local column = (p.x - plane.left) / plane:get_scale()
				if column >= 0 and column <= width then playing.go(column * of.per / of.rate) end
			end
			-- As `around`, but with a plane and a state of its own, and a click that goes to a time instead of what "content:click" is bound to.
			local derived = { is_draft = around.is_draft, tried_background = around.tried_background, timers = around.timers, click = go_to, drag_of = around.drag_of, refuse = around.refuse, clock = around.clock,
				opens = around.opens, link_to = around.link_to, follow_link = around.follow_link, confirm = around.confirm, frame = around.frame, make_room = around.make_room, window_size = around.window_size,
				press = around.press, resource = around.resource, viewed_part = around.viewed_part, saved_state = also.saved_of(around, "spectrogram"), resource_client = around.resource_client, types = around.types, person = around.person,
				kept = around.kept:get_scoped_state("spectrogram"), now_ms = around.now_ms, log = around.log, show_message = around.show_message, begins = around.begins, read = around.read, read_again = around.read_again,
				replace = around.replace, note = around.note, label = around.label, key = around.key, sign = around.sign, get_address = around.get_address, follow = around.follow, add = around.add, put_in_trash = around.put_in_trash,
				get_theme = around.get_theme, small = around.small, small_again = around.small_again, did = around.did, on_state_changed = around.on_state_changed, copy = around.copy, copied = around.copied, edited = around.edited,
				run = around.run } --: is(derived, way.ViewerContext)
			local on = on_plane.new(derived, "film", nil)
			placed = on

			-- inner: the tiles with the rows and colors `look` names. timer: draws the line again.
			local look, inner, timer, is_closed = "", nil, nil, false --: is(inner, Optional(larges.LargeImageView)); is(timer, Optional(timers.Timer))
			local follower = changes.create_change_reader(function() seen:record_change("") end)
			local is_followed = false
			local texts, kept_texts = {}, 0 --: is(texts, Map(String, layouts.TextLayout))
			local function laid(text)
				--: is(text, String)
				--: returns(layouts.TextLayout)
				local known = texts[text]
				if known then return known end
				if kept_texts >= MOST_TEXTS then texts, kept_texts = {}, 0 end
				local new = layouts.create_layout(text, around.person.get_text_style(TEXT))
				texts[text], kept_texts = new, kept_texts + 1
				return new
			end
			local function mark(list, x, y, w, h)
				--: is(list, display_list.DisplayList); is(x, Number); is(y, Number); is(w, Number); is(h, Number)
				--: returns()
				list:fill(x - EDGE, y - EDGE, w + 2 * EDGE, h + 2 * EDGE, DARK)
				list:fill(x, y, w, h, LINE)
			end
			-- w, h: the size of the whole picture. part: what is seen of it.
			local function label(list, rows, w, h, part)
				--: is(list, display_list.DisplayList); is(rows, String); is(w, Number); is(h, Number); is(part, controls.Box)
				--: returns()
				local rate, right, bottom = of.rate, part.x + part.width, part.y + part.height
				local low = scales.frequency_from_height(rows, rate, max(0, min(1, 1 - bottom / h)))
				local high = scales.frequency_from_height(rows, rate, max(0, min(1, 1 - part.y / h)))
				local function place(hz)
					--: is(hz, Number)
					--: returns(Number)
					return (1 - scales.height_from_frequency(rows, rate, hz)) * h
				end
				local values = rows == "linear" and scales.list_multiples(scales.FREQUENCY_STEPS_HZ, low, high, APART_HZ * rate / 2 / h) or scales.list_round_numbers(low, high, place, APART_HZ)
				for _, hz in ipairs(values) do
					local y = place(hz)
					-- The highest ones leave the corner to the times.
					if y >= part.y + BELOW + 2 * TEXT + MARK and y <= bottom - TEXT / 2 then
						local text = laid(scales.format_frequency(hz))
						local ink = text:get_ink_box()
						mark(list, part.x, y - 0.5, MARK, 1)
						list:text(text, part.x + MARK + 3, y - (ink.y0 + ink.y1) / 2, LINE, nil, HALO)
					end
				end
				local seconds = width * of.per / rate / w
				local last = min(right * seconds, width * of.per / rate)
				for _, time in ipairs(scales.list_multiples(scales.TIME_STEPS_SECONDS, part.x * seconds, last, APART_TIME * seconds)) do
					local x = time / seconds
					local text = laid(scales.format_time(time, APART_TIME * seconds <= 0.5))
					local ink = text:get_ink_box()
					if x + 3 + ink.x1 <= right then
						mark(list, x - 0.5, part.y + BELOW, 1, MARK)
						list:text(text, x + 3, part.y + BELOW + 3 - ink.y0, LINE, nil, HALO)
					end
				end
			end
			-- Where the pointer is on the picture, in its columns and rows as it's seen first.
			local over, over_x, over_y = changes.create_change_log(), nil, nil --: is(over_x, Optional(Number)); is(over_y, Optional(Number))
			on.plane:set_pointer_move_callback(function(x, y)
				if x == over_x and y == over_y then return end
				over_x, over_y = x, y
				over:record_change("")
			end)
			-- peaks: the whole file's, once they are complete: the waveform is of the first sound. A new picture then, whose tiles are painted again but not measured.
			local peaks, is_asked = nil, false --: is(peaks, Optional(films.WaveformPeaks))
			local path = track == 1 and o.path_of(around.get_address()) or nil
			local function look_for_peaks()
				if is_closed or peaks or not path then return end
				local hear = not is_asked and look_for_peaks or nil
				is_asked = true
				local known = o.peaks_of(path, hear)
				if known and known.is_complete then
					peaks = known
					seen:record_change("")
				end
			end
			look_for_peaks()
			local function tiles(rows, colors)
				--: is(rows, String); is(colors, String)
				--: returns(larges.LargeImageView)
				local now, name = inner, rows .. " " .. colors .. (peaks and " clipped" or "")
				if now and look == name then return now end
				if now then now:release() end
				local new = larges.create_view(of.picture(rows, colors, peaks), all)
				inner, look, is_followed = new, name, false
				return new
			end
			local function paint(list, w, h, part, scale)
				--: is(list, display_list.DisplayList); is(w, Number); is(h, Number); is(part, controls.Box); is(scale, Number)
				if is_closed or w <= 0 or h <= 0 then return end
				local rows, colors = o.look()
				local now = tiles(rows, colors)
				if follower.is_invalidated or not is_followed then
					is_followed = true
					changes.track_reads(follower, function()
						now.changes:record_read("")
						playing.changes:record_read("now")
						styles:record_read("")
						return true
					end)
				end
				-- Silence has this color, and so has what isn't measured yet.
				list:fill(0, 0, w, h, spectrogram.get_color_map(colors)[1] or 0)
				now:draw(list, w, h, part, scale)
				local x, wide = playing.position() * of.rate / of.per * w / width, 1 / max(1, scale)
				list:fill(x - EDGE - wide / 2, 0, wide + 2 * EDGE, h, DARK)
				list:fill(x - wide / 2, 0, wide, h, LINE)
				label(list, rows, w, h, part)
				if playing.is_playing() and not timer then
					local ms_a_pixel = 1000 * width * of.per / of.rate / (w * scale)
					timer = all:schedule_after(max(SOONEST, min(LATEST, ms_a_pixel)), function()
						timer = nil
						seen:record_change("")
					end)
				end
			end
			--: is(paint, Paint)
			local large = setmetatable({ changes = seen, paint = paint }, Drawn)

			local film_view = playing.view
			local view = { page = function() return on.page(width, height, "nothing", nil) end, size = function(w, h) return on.size(width, height, width, height, w, h) end,
				shape = function() return on.shape(width, height) end, zoom = on.zoom, find_large_image = function() return large end, about = film_view.about, toolbars = film_view.toolbars,
				choosers = film_view.choosers, label = film_view.label, get_status_message = film_view.get_status_message, notes = function()
					over:record_read("")
					styles:record_read("")
					local x, y = over_x, over_y
					if not x or not y or x < 0 or x > width or y < 0 or y > height then
						local others = film_view.notes
						if others then return others() end
						return nil, false
					end
					local rows = o.look()
					-- Tenths where a pixel is less than half a second.
					local text = scales.format_frequency(scales.frequency_from_height(rows, of.rate, 1 - y / height)) .. " · " .. scales.format_time(x * of.per / of.rate, of.per / of.rate / on.plane:get_scale() < 0.5)
					return text, true
				end, actions = function()
					-- All but what changes the live display, which isn't seen here.
					local out = {} --: is(out, List(invoking.Action))
					for _, one in ipairs(film_view.actions()) do if one.id ~= "next_visualization" then out[#out + 1] = one end end
					return out
				end, serialize_state = function() return nil end, check_for_changes = way.do_nothing, close = function(done)
					is_closed = true
					local waiting, now = timer, inner
					if waiting then all:cancel_timer(waiting) end
					if now then now:release() end
					timer, inner = nil, nil
					changes.stop_tracking_reads(follower)
					on.plane:set_pointer_move_callback(nil)
					of.close()
					on.close()
					done()
				end, is_paper = false } --: is(view, way.View)
			told(view)
		end)
	end

	-- A video with sound has the view as well, and opens as the video whatever the setting for audio files says.
	local function kind_of(around)
		--: is(around, way.ViewerContext)
		--: returns(Optional(also.Kind))
		return kinds.category_id_from_file_name(around.resource.name) == "audio" and AUDIO or nil
	end
	local other = { view_id = "spectrogram", action = "as_spectrogram", open = open, offers = function(around, _, hear)
		local playing = playing_of[around]
		hear(playing ~= nil and playing.track() ~= nil)
	end, shares = false, blocked = "", cant = "Can't show the file as a spectrogram: the audio can't be read.", is_initial_view = function(around) return kind_of(around) ~= nil and o.view_of() == "spectrogram" end, kind = kind_of } --: is(other, also.AlternativeView)
	local own = { other = other, plays = function(around, playing)
		playing_of[around] = playing
		-- A Playing leads back to its `around`, so a weak key alone would never let go of it.
		return function() if playing_of[around] == playing then playing_of[around] = nil end end
	end, restyle = function() styles:record_change("") end } --: is(own, Spectrograms)
	return own
end
