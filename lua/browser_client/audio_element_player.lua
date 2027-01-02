-- Plays an audio file of a folder in a page for pdog.inline_playback, with the browser's own <audio>. On the desktop it's pdog.sound_voices.
--
--   playing_here.new(browser, types, sound, from) -> playing_here.Voices. from: waveforms(told): told(the computer's audio_analysis.waveforms); file_of(part): the File that a Thing is. sound: the computer's settings as they were when the page was loaded: first_volume() and master(), from 0 to 1
--     (sound.default_volume_percent, sound.master_volume_percent), after() (sound.after_playing), display() (what moves with the sound, pdog.audio_level_animation' Display).
--     Each file that plays has an <audio> of its own, which isn't in the document: the row and the bar are its controls.
--
-- What moves with the sound is drawn here and not with the page: the element with the class LEVELS (browser_client.bar makes it) gets its shape as the CSS property --levels
-- each time it is another one, so that the page isn't described anew 30 times a second. The kind that the person chooses is kept for as long as the page is, as a page
-- can't write the computer's settings.
local browsers = require("web.browser")
local contents = require("browser_client.file_urls")
local described = require("web.type_descriptions")
local files = require("files.file")
local moving_levels = require("pdog.audio_level_animation")
local curves = require("ui.curve")
local toolbars = require("ui.toolbar")
local waveforms = require("audio_analysis.waveforms")
local timers = require("ui.timer")
local playing_here = require("pdog.inline_playback")
local thing = require("pdog.resource")

local M = {}

local Sound = {} --: is_interface(Sound)
function Sound.first_volume()
	--: returns(Number)
end
function Sound.after()
	--: returns(String)
end
function Sound.master()
	--: returns(Number)
end
function Sound.display()
	--: returns(moving_levels.Display)
end
--: Files = {
--:   waveforms = Function({ Function({ waveforms.Waveforms }, {}) }, {}),
--:   file_of = Function({ thing.Resource }, { files.File }),
--: }
--: is_data_type(Files)

-- MediaError's.
local NETWORK = 2
-- How many samples the browser's spectrum is made of, as on the desktop (pdog.player_spectrum).
local SIZE = 2048
-- What is added to an AnalyserNode's levels so that 0 dB is a sine as loud as possible: it divides by the count of samples, where half of it is such a sine's
-- share, and its Blackman window lets 0.42 of it through: -20 * log10(0.42 / 2).
local CALIBRATION = 13.56
-- The class of the element that shows what moves with the sound.
M.LEVELS = "bar_levels"

local floor, max, min = math.floor, math.max, math.min

-- The outline of what ui.toolbar's `levels` draws, as a CSS polygon() in shares of the element.
function M.shape(kind, values)
	--: is(kind, String); is(values, List(Number))
	--: returns(String)
	local points = {} --: is(points, List(String))
	local function add(x, y)
		--: is(x, Number); is(y, Number)
		--: returns()
		points[#points + 1] = floor(x * 1000 + 0.5) / 10 .. "% " .. floor(max(0, min(1, y)) * 1000 + 0.5) / 10 .. "%"
	end
	if kind == "spectrum" then
		local bars = floor(#values / 2)
		for i = 1, bars do
			local level, peak = values[i] or 0, values[bars + i] or 0
			local left, right, top = (i - 1) / bars, (i - 0.2) / bars, 1 - max(0.04, level)
			add(left, 1)
			-- The mark of the peak, above the bar.
			if peak > level + 0.06 then
				add(left, 1 - peak)
				add(right, 1 - peak)
				add(right, 1 - peak + 0.06)
				add(left, 1 - peak + 0.06)
			end
			add(left, top)
			add(right, top)
			add(right, 1)
		end
	elseif kind == "smooth" then
		-- As toolbar.draw_levels: the curve through the bars' heights, flat to both edges. Before it, joined at the left edge where nothing is seen of it, a band
		-- along the curve through the peaks.
		local bars = floor(#values / 2)
		local heights, peaks = curves.interpolate_catmull_rom(values, 0, bars), curves.interpolate_catmull_rom(values, bars, bars)
		local function along(of, lower, is_back)
			--: is(of, List(Number)); is(lower, Number); is(is_back, Boolean)
			--: returns()
			local count = #of
			for n = 1, count do
				local i = is_back and count + 1 - n or n
				add((0.5 + (i - 1) * (bars - 1) / max(1, count - 1)) / bars, 1 - max(0.04, of[i] or 0) + lower)
			end
		end
		if bars > 0 then
			add(0, 1)
			add(0, 1 - max(0.04, peaks[1] or 0))
			along(peaks, 0, false)
			add(1, 1 - max(0.04, peaks[#peaks] or 0))
			add(1, 1 - max(0.04, peaks[#peaks] or 0) + 0.04)
			along(peaks, 0.04, true)
			add(0, 1 - max(0.04, peaks[1] or 0) + 0.04)
			add(0, 1 - max(0.04, heights[1] or 0))
			along(heights, 0, false)
			add(1, 1 - max(0.04, heights[#heights] or 0))
			add(1, 1)
		end
	else
		-- A line: along its upper side and back along its lower one.
		local count = #values
		for i = 1, count do add((i - 1) / max(1, count - 1), 0.5 - (values[i] or 0) / 2 - 0.04) end
		for i = count, 1, -1 do add((i - 1) / max(1, count - 1), 0.5 - (values[i] or 0) / 2 + 0.04) end
	end
	return #points > 0 and "polygon(" .. table.concat(points, ", ") .. ")" or "inset(50%)"
end

function M.new(browser, types, sound, from)
	--: is(browser, browsers.Window); is(types, described.TypeDescriptions); is(sound, Sound); is(from, Files)
	--: returns(playing_here.Voices)
	local chosen = nil --: is(chosen, Optional(String))
	local function display()
		--: returns(moving_levels.Display)
		local set = sound.display()
		local now = { visualization_type = chosen or moving_levels.visualization_type_from_settings(set.visualization_type, set.shape or "bars"), bars = set.bars, scale = set.scale, fall_ms = set.fall_ms, hold_ms = set.hold_ms } --: is(now, moving_levels.Display)
		return now
	end
	-- context: made when a file first plays, which a person began: before that a browser lets none run. heard: the look() of the file that played last.
	local context = nil --: is(context, Optional(browsers.AudioContext))
	local heard = nil --: is(heard, Optional(Function({}, { Optional(moving_levels.AudioAnalysis) })))
	local clock, is_stale, is_drawing = timers.new(), false, false
	local moving = moving_levels.new({ timers = clock, now_ms = function() return browser.performance.now() end, display = display, read_audio_analysis = function()
		local look = heard
		return look and look() or nil
	end, sounds = function() return heard ~= nil end, on_values_changed = function() is_stale = true end })
	local function draw()
		clock:run_due_timers(browser.performance.now())
		local kind, values = display().visualization_type, moving.values()
		local node = is_stale and browser.HTMLElement.of(browser.document.querySelector("." .. M.LEVELS)) or nil
		if node then node.style.setProperty("--levels", M.shape(kind, values)) end
		is_stale = false
		local moves = heard ~= nil
		for _, value in ipairs(values) do moves = moves or value ~= 0 end
		if moves and kind ~= "none" then browser.requestAnimationFrame(draw) else is_drawing = false end
	end
	local function draw_on()
		if is_drawing or display().visualization_type == "none" then return end
		is_drawing = true
		browser.requestAnimationFrame(draw)
	end
	-- The look() of an <audio>: its sound goes through an AnalyserNode from when the context runs.
	local function look_of(audio)
		--: is(audio, browsers.HTMLAudioElement)
		--: returns(Function({}, { Optional(moving_levels.AudioAnalysis) }))
		local analyser = nil --: is(analyser, Optional(browsers.AnalyserNode))
		local samples, levels = browser.Float32Array.new(browser.ArrayBuffer.new(SIZE * 4)), browser.Float32Array.new(browser.ArrayBuffer.new(SIZE * 2))
		local function look()
			--: returns(Optional(moving_levels.AudioAnalysis))
			local all = context
			if not all or all.state ~= "running" or audio.paused or audio.ended then return nil end
			local node = analyser
			if not node then
				local made = all.createAnalyser()
				made.fftSize, made.smoothingTimeConstant = SIZE, 0
				all.createMediaElementSource(audio).connect(made).connect(all.destination)
				node, analyser = made, made
			end
			node.getFloatTimeDomainData(samples)
			node.getFloatFrequencyData(levels)
			local wave, decibels = {}, {} --: is(wave, List(Number)); is(decibels, List(Number))
			for i = 0, SIZE - 1 do wave[#wave + 1] = samples.at(i) or 0 end
			for i = 0, SIZE / 2 - 1 do decibels[#decibels + 1] = (levels.at(i) or -math.huge) + CALIBRATION end
			local new = { samples = wave, decibels = decibels, rate = all.sampleRate } --: is(new, moving_levels.AudioAnalysis)
			return new
		end
		return look
	end
	local own = { first_volume = sound.first_volume, get_end_action = sound.after, display = display, set_visualization_type = function(kind)
		chosen = kind
		is_stale = true
		draw_on()
	end, open = function(one, wanted, hear, told)
		local part, type_ = thing.find_part_of_type(types, one, "files.file.File"), contents.media_type(one.name)
		local node = browser.document.createElement("audio")
		local audio = browser.HTMLAudioElement.of(node)
		if not part or not type_ or not audio then return told(nil, "this browser can't play it") end
		local trouble = nil --: is(trouble, Optional(String))
		audio.preload = "metadata"
		audio.src = contents.address(browser, part, type_)
		if wanted.start_seconds > 0 then audio.currentTime = wanted.start_seconds end
		audio.volume, audio.playbackRate = wanted.volume * sound.master(), wanted.speed
		local look = look_of(audio)
		-- measured: the computer's waveform of the file, once it has all of it. wave: what the timeline draws of it, for a file of wave_length seconds.
		local measured, wave, wave_length, is_closed = nil, nil, 0, false --: is(measured, Optional(waveforms.Waveform)); is(wave, Optional(toolbars.Waveform)); is(wave_length, Number)
		from.waveforms(function(there)
			there.read_waveform(from.file_of(part), function(found)
				if found.discriminator ~= "done" or is_closed then return end
				measured = found.value
				hear()
			end)
		end)
		audio.listen.loadedmetadata(hear)
		audio.listen.durationchange(hear)
		audio.listen.play(hear)
		audio.listen.playing(function()
			heard = look
			draw_on()
		end)
		local function rest()
			if heard == look then heard = nil end
		end
		audio.listen.pause(rest)
		audio.listen.ended(rest)
		audio.listen.pause(hear)
		audio.listen.timeupdate(hear)
		audio.listen.ended(hear)
		audio.listen.error(function()
			local why = audio.error
			trouble = why and why.code == NETWORK and "the connection was lost" or "this browser can't play it"
			hear()
		end)
		local voice = { play = function()
			if audio.ended then audio.currentTime = 0 end
			local all = context or browser.AudioContext.new()
			context = all
			if all.state == "suspended" then all.resume()["then"](function() end, function() end) end
			-- A browser can refuse to play before the person has done something in the page: then it stays paused, and the row offers to play.
			audio.play()["then"](function() end, hear)
		end, pause = function() audio.pause() end, seek = function(at) audio.currentTime = at end, set_volume = function(volume) audio.volume = volume * sound.master() end, close = function()
			rest()
			is_closed = true
			audio.pause()
			-- Ends the connection.
			node.removeAttribute("src")
			audio.load()
		end, is_playing = function() return not audio.paused and not audio.ended end, has_playback_ended = function() return audio.ended end, get_position_seconds = function() return audio.currentTime end, length = function()
			-- Not a number until the metadata is there, and without end for a stream.
			local seconds = audio.duration
			return seconds == seconds and seconds < math.huge and seconds or 0
		end, problem = function() return trouble end, read_audio_analysis = look, peaks = function()
			local seconds, known = audio.duration, measured
			if not known or not (seconds > 0 and seconds < math.huge) then return nil end
			if not wave or wave_length ~= seconds then wave, wave_length = { sample_pairs = "", pair_count = 0, known_fraction = known.duration_seconds / seconds, samples = known.sample_ranges }, seconds end
			return wave
		end } --: is(voice, playing_here.Voice)
		told(voice, "")
	end } --: is(own, playing_here.Voices)
	return own
end

M.Sound = Sound

return M
