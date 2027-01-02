-- video.video_player with the films of data/tests/film/ (see lua/pdog_tests/film_test.lua) and a pretended speaker, whose time only the tests move.
local films = require("video.video_reader")
local outputs = require("audio_io.pulse_sound_output")
local players = require("video.video_player")
local stretch = require("video.time_stretcher")
local support = ...
local eq, memory, c = support.eq, support.memory, support.libc

local locked_process_harness = require("pdog_tests.locked_process_test_harness")(support)
local sockets, signal, started, wait_for = locked_process_harness.socket_event_loop, locked_process_harness.signal_process, locked_process_harness.started_processes, locked_process_harness.wait_until
local idle, start_locked_process = locked_process_harness.idle_socket, locked_process_harness.replaceable_start_process
local open_film = films({ files = support.files, memory = memory, root = support.root, event_loop = sockets, now_ms = support.now_ms, start_process = locked_process_harness.start_process })

-- What plays: `playing`, the last one. Its test says how far it is.
local speaker = {}
function speaker:play(sound, options)
	local one = { sound = sound, volume = options.volume, place = 0, sent = 0, samples = {}, is_stopped = false }
	function one:get_position_samples() return self.place end
	function one:stop() self.is_stopped = true end
	function one:set_volume(volume) self.volume = volume end
	self.playing, self.count = one, (self.count or 0) + 1
	return one
end
-- Lets it play until n samples were heard.
local function hear(n)
	local one = speaker.playing
	while one.sent < n do
		local count, samples = math.min(441, n - one.sent), nil
		wait_for(function()
			samples = one.sound.read_samples(one.sent, count)
			return samples
		end, "samples")
		for i = 0, count - 1 do one.samples[one.sent + i] = samples:get(i * one.sound.channels) end
		one.sent = one.sent + count
	end
	one.place = n
end

local play_film = players({ memory = memory, sound_output = speaker, schedule = sockets.schedule, now_ms = support.now_ms })
local function open(name, options, play)
	local film, why
	open_film({ path = support.root .. "/data/tests/film/" .. name }, function(...) film, why = ... end)
	wait_for(function() return film or why end)
	assert(film, why)
	speaker.playing = nil
	return (play or play_film)(film, options), film
end
local function close(player, film)
	player:close()
	player:close()
	film:close()
end

-- Which picture it is, as in lua/pdog_tests/film_test.lua.
local function which(shown)
	return shown and math.floor(shown.pixels:get(math.floor(shown.height / 2) * shown.width + math.floor(shown.width / 2)) % 256 * 219 / 255 / 4 + 0.5)
end
-- Waits until picture n is the one that's seen.
local function see(player, n)
	wait_for(function() return which((player:get_current_frame())) == n end, "picture " .. n)
end
-- The picture of small.mkv, whose times are whole milliseconds, that is seen after so many seconds.
local function seen_at(at)
	local n = 0
	while math.floor((n + 1) * 1001 / 24 + 0.5) / 1000 <= at + 1e-9 do n = n + 1 end
	return n
end
local function near(a, b, most) return math.abs(a - b) <= most end

local T = {}

T.the_pictures_follow_the_sound = function()
	local player, film = open("small.mkv")
	see(player, 0)
	eq(speaker.playing, nil)
	player:play()
	eq(player.is_playing, true)
	wait_for(function() return speaker.playing end)
	eq(speaker.playing.volume, 1)
	-- The film's sound has 8000 samples a second, and its sample n is n / 32768.
	for place = 0, 15500, 500 do
		hear(place)
		local _, at = player:get_current_frame()
		assert(near(at, place / 8000, 1e-9))
		see(player, seen_at(place / 8000))
	end
	for i = 0, 15499 do eq(speaker.playing.samples[i] * 32768, i) end
	-- For a frame of the window that comes later.
	wait_for(function() return which((player:get_current_frame(43))) == 47 end, "the next picture")
	local one = speaker.playing
	hear(17000)
	wait_for(function() return player.has_playback_ended end)
	eq(player.is_playing, false)
	eq(one.is_stopped, true)
	local shown, at = player:get_current_frame()
	eq(which(shown), 47)
	assert(near(at, 2.002, 0.01), at)
	-- And from the beginning.
	player:play()
	see(player, 0)
	wait_for(function() return speaker.playing ~= one end)
	hear(100)
	eq(speaker.playing.samples[99] * 32768, 99)
	close(player, film)
	eq(player.error_message, nil)
end

T.lines_that_are_pictures_follow_too = function()
	-- lua/pdog_tests/film_test.lua describes drawn.mkv: number n is 40 + n wide, and in the first subtitles it begins at 2n.
	local player, film = open("drawn.mkv", { subtitle_track_number = 1, start_seconds = 4.1 })
	local function wide() local line = player:get_subtitle_lines()[1] return line and line.images[1].width end
	wait_for(function() return wide() == 42 end, "the third picture")
	eq(player:get_subtitle_lines(), player:get_subtitle_lines())
	player:seek(2.2) wait_for(function() return wide() == 41 end, "the second picture")
	player:seek(3.7) eq(wide(), nil)
	player:select_subtitle_track(2) wait_for(function() return wide() == 41 end, "the second picture of the DVD")
	eq(player.error_message, nil)
	close(player, film)
end

T.the_lines_follow_too = function()
	-- texts.mkv has no sound: the clock runs by itself. Line n begins at 5n + 1.
	local player, film = open("texts.mkv", { subtitle_track_number = 1, start_seconds = 5.9 })
	local function text(ahead)
		local all = {}
		for i, line in ipairs(player:get_subtitle_lines(ahead)) do all[i] = line.text end
		return table.concat(all, "|")
	end
	local function read(what)
		wait_for(function() return text() == what end, "lines that are " .. what)
	end
	read("Line 0")
	see(player, which((player:get_current_frame())) or 0)
	player:play()
	eq(text(200), "Line 0|Line 1")
	read("Line 0|Line 1")
	-- The same table, so that nobody has to draw again.
	eq(player:get_subtitle_lines(), player:get_subtitle_lines())
	local _, at = player:get_current_frame()
	assert(at >= 6 and at < 8, at)
	player:pause()
	player:seek(100) eq(text(), "")
	player:seek(151) read("Line 30")
	player:seek(31.5) read("Line 6")
	-- While it's dragged, the last ones are shown where they belong, and others when the hand rests.
	player:scrub_to(37) eq(text(), "Line 7")
	player:scrub_to(171.5) eq(text(), "") read("Line 34")
	player:seek(36.5) read("Line 7")
	-- The others, none, and those of another film.
	player:select_subtitle_track(2) eq(text(), "") player:seek(4.5) read("A SIGN!x|after")
	player:select_subtitle_track(nil) eq(text(), "")
	local other, why
	open_film({ bytes = "1\n00:00:04,000 --> 00:00:05,000\nof another file\n\n" }, function(...) other, why = ... end)
	wait_for(function() return other or why end)
	player:select_subtitle_track(1, assert(other, why)) read("of another file")
	assert(not pcall(player.select_subtitle_track, player, 3))
	eq(player.error_message, nil)
	close(player, film)
	other:close()
end

T.lines_that_cant_be_read = function()
	local player, film = open("texts.mkv", { subtitle_track_number = 1 })
	local asked = 0
	function film:read_subtitle_lines(_, _, _, done)
		asked = asked + 1
		sockets.schedule(function() done(nil, "nobody reads") end, 0)
		return { cancel = function() end }
	end
	player:seek(1)
	wait_for(function() return player.error_message end)
	eq(player.error_message, "nobody reads")
	-- It's tried a few times, and the film plays all the same.
	wait_for(function() return asked >= 5 end)
	player:play()
	local _, before = player:get_current_frame()
	wait_for(function() return select(2, player:get_current_frame()) > before + 0.3 end)
	eq(asked, 5) eq(#player:get_subtitle_lines(), 0)
	close(player, film)
end

T.pausing_and_going_on = function()
	local player, film = open("small.mkv", { volume = 0.5, start_seconds = 0.5 })
	player:play()
	wait_for(function() return speaker.playing end)
	eq(speaker.playing.volume, 0.5)
	player:set_volume(0.25)
	eq(speaker.playing.volume, 0.25)
	hear(4000)
	eq(speaker.playing.samples[0] * 32768, 4000)
	-- The server had more than what was heard.
	speaker.playing.place = 2000
	player:pause()
	eq(speaker.playing.is_stopped, true)
	local _, at = player:get_current_frame()
	eq(at, 0.75)
	idle:receive(16, 20)
	_, at = player:get_current_frame()
	eq(at, 0.75)
	see(player, seen_at(0.75))
	player:play()
	hear(1000)
	eq(speaker.playing.samples[0] * 32768, 6000)
	close(player, film)
end

T.going_elsewhere = function()
	local player, film = open("small.mkv")
	player:play()
	wait_for(function() return speaker.playing end)
	local one = speaker.playing
	-- The last one counts.
	for _, at in ipairs({ 1.9, 0.1, 1.2, 0.3, 1.5 }) do player:seek(at) end
	eq(one.is_stopped, true)
	wait_for(function() return speaker.playing ~= one end)
	hear(100)
	eq(speaker.playing.samples[0] * 32768, 12000)
	see(player, seen_at(1.5 + 100 / 8000))
	local count = speaker.count
	-- As somebody drags: a key frame soon, and when the hand rests, the picture itself. Silence until it's let go.
	player:scrub_to(1)
	player:scrub_to(1.1)
	local _, at = player:get_current_frame()
	eq(at, 1.1)
	see(player, 26)
	eq(speaker.count, count)
	player:seek(0.25)
	see(player, 6)
	wait_for(function() return speaker.count > count end)
	hear(10)
	eq(speaker.playing.samples[0] * 32768, 2000)
	-- Beyond both ends.
	player:pause()
	player:seek(-3)
	see(player, 0)
	player:seek(100)
	see(player, 47)
	close(player, film)
end

T.one_picture_after_the_other = function()
	local player, film = open("small.mkv")
	see(player, 0)
	player:step_frames(1)
	see(player, 1)
	for _ = 1, 20 do player:step_frames(1) end
	see(player, 21)
	player:step_frames(-1)
	player:step_frames(-1)
	see(player, 19)
	player:step_frames(-9)
	see(player, 10)
	player:step_frames(5)
	player:step_frames(-3)
	see(player, 12)
	local shown, at = player:get_current_frame()
	eq(at, shown.timestamp_seconds)
	player:step_frames(-100)
	see(player, 0)
	player:step_frames(100)
	see(player, 47)
	-- From where it's playing, and on from there.
	player:seek(1)
	player:play()
	wait_for(function() return speaker.playing end)
	hear(80)
	-- That is in picture 24.
	player:step_frames(1)
	eq(player.is_playing, false)
	see(player, 25)
	close(player, film)
	assert(not pcall(function() player:seek(0) end))
end

T.what_comes_next_is_known_before = function()
	local player, film = open("small.mkv")
	see(player, 0)
	eq(player:find_likely_next_frame(), nil)
	player:play()
	wait_for(function() return speaker.playing end)
	-- Draws picture n, and waits for the one that is `step` later, as that's decoded by then.
	local function draw(n, step)
		hear(math.floor((n + 0.5) * 1001 / 24 * 8))
		see(player, n)
		local coming = nil
		wait_for(function()
			coming = player:find_likely_next_frame()
			return coming
		end, "what comes after " .. n)
		eq(which(coming), n + step)
	end
	for n = 1, 6 do draw(n, 1) end
	-- One that was late doesn't count, but whoever always leaves one out will do it again.
	draw(8, 1)
	draw(10, 1)
	draw(12, 1)
	draw(14, 2)
	draw(16, 2)
	-- And back.
	draw(17, 1)
	player:pause()
	eq(player:find_likely_next_frame(), nil)
	close(player, film)
end

T.other_speeds = function()
	local player, film = open("small.mkv", { speed = 2 })
	player:play()
	wait_for(function() return speaker.playing end)
	hear(4000)
	local _, at = player:get_current_frame()
	assert(near(at, 1, 1e-9))
	-- It had no time for those in between, and yet it stops at the right one.
	player:pause()
	see(player, 23)
	-- The sound goes up all the time, so it says where it is: at most 15 ms away, and as much again within a piece.
	for i = 0, 3999, 50 do assert(near(speaker.playing.samples[i] * 32768, 2 * i, 0.045 * 8000), "sample " .. i) end
	local one = speaker.playing
	player:set_speed(0.5)
	_, at = player:get_current_frame()
	assert(near(at, 1, 1e-9))
	player:play()
	wait_for(function() return speaker.playing ~= one end)
	hear(1000)
	_, at = player:get_current_frame()
	assert(near(at, 1.0625, 1e-9))
	assert(not pcall(function() player:set_speed(0) end))
	close(player, film)

	-- The pitch stays: as many waves, and no jumps.
	for _, speed in ipairs({ 0.5, 3 }) do
		local rate, hertz = 48000, 220
		local step = 2 * math.pi * hertz / rate
		local read = stretch(memory, rate, 2, speed, function(from, count)
			local out = memory.Floats(count * 2)
			for i = 0, count - 1 do
				out:set(2 * i, math.sin((from + i) * step))
				out:set(2 * i + 1, -math.sin((from + i) * step))
			end
			return out
		end)
		local waves, last = 0, 0
		for piece = 0, 99 do
			local some = read(piece * 480, 480)
			for i = 0, 479 do
				local v = some:get(2 * i)
				eq(some:get(2 * i + 1), -v)
				assert(near(v, last, 1.1 * step), "a jump")
				if last < 0 and v >= 0 then waves = waves + 1 end
				last = v
			end
		end
		assert(near(waves, hertz, 2), waves .. " waves")
	end
end

T.films_without_a_sound_or_without_pictures = function()
	local player, film = open("uneven.mp4")
	local count = speaker.count
	local before = support.now_ms()
	player:seek(1.5)
	player:play()
	local last, seen = nil, {}
	wait_for(function()
		local shown = player:get_current_frame()
		if shown and shown ~= last and shown.timestamp_seconds > 1.4 then
			seen[#seen + 1] = which(shown)
			last = shown
		end
		return player.has_playback_ended
	end)
	eq(speaker.count, count)
	assert(support.now_ms() - before >= 480)
	eq(seen[#seen], 47)
	close(player, film)

	player, film = open("cover.flac")
	player:play()
	wait_for(function() return speaker.playing end)
	hear(12100)
	wait_for(function() return player.has_playback_ended end)
	local shown, at = player:get_current_frame()
	eq(shown, nil)
	eq(at, 1.5)
	assert(not pcall(function() player:step_frames(1) end))
	close(player, film)

	-- Without one that it has.
	player, film = open("small.mkv")
	player:select_sound_track(nil)
	count = speaker.count
	player:play()
	-- The clock runs by itself, so on a busy computer any of them can be left out. It has to go on, and stay with the clock.
	local shown_n, shown_at
	wait_for(function()
		local one, seen_until = player:get_current_frame()
		shown_n, shown_at = which(one), seen_until
		return shown_n and shown_n >= 3
	end, "picture 3 or a later one")
	assert(shown_n <= seen_at(shown_at), "a picture before its time")
	eq(speaker.count, count)
	player:select_sound_track(1)
	wait_for(function() return speaker.count > count end)
	close(player, film)
end

T.a_film_that_does_not_come = function()
	local player, film = open("small.mkv")
	see(player, 0)
	-- As with a disk that doesn't answer.
	for _, process in ipairs(started) do signal(process, c.SIGSTOP) end
	player:seek(1.5)
	player:play()
	local before = support.now_ms()
	for _ = 1, 1000 do player:get_current_frame() end
	player:seek(1)
	player:pause()
	player:play()
	local shown, at = player:get_current_frame()
	assert(support.now_ms() - before < 1000, "it waits")
	-- What was there stays.
	eq(which(shown), 0)
	eq(at, 1)
	for _, process in ipairs(started) do signal(process, c.SIGCONT) end
	see(player, 23)
	close(player, film)
end

T.what_keeps_dying = function()
	local player, film = open("small.mkv")
	see(player, 0)
	-- Once: it goes on.
	signal(started[#started], c.SIGKILL)
	player:seek(1)
	see(player, 23)
	-- Always: it's given up soon, and the clock goes on to the end.
	locked_process_harness.replaceable_start_process = function() return nil, "no more of these" end
	local count = #started
	for _, process in ipairs(started) do signal(process, c.SIGKILL) end
	player:seek(0.2)
	player:play()
	wait_for(function() return speaker.playing end)
	hear(16100)
	wait_for(function() return player.has_playback_ended end)
	eq(player.error_message, "no more of these")
	eq(#started, count)
	for i = 0, 16000, 100 do eq(speaker.playing.samples[i], 0) end
	-- Going elsewhere tries again.
	locked_process_harness.replaceable_start_process = start_locked_process
	player:seek(0.5)
	eq(player.error_message, nil)
	see(player, 11)
	close(player, film)
end

T.its_size = function()
	local player, film = open("small.mkv", { frame_size = { width = 32, height = 24 } })
	see(player, 0)
	eq(player:get_current_frame().width, 32)
	player:set_frame_size({ width = 16, height = 12 })
	wait_for(function() return player:get_current_frame().width == 16 end)
	player:set_frame_size(nil)
	wait_for(function() return player:get_current_frame().width == 64 end)
	eq(which((player:get_current_frame())), 0)
	close(player, film)
end

-- With the real output, and nobody at its other end.
T.without_a_sound_server = function()
	local out = outputs.create_sound_output({ connect = function() return nil, "there is none" end, read_cookie = function() end, watch = sockets.watch_descriptor, schedule = sockets.schedule,
		now_ms = support.now_ms, memory = memory, log = function() end, app_name = "Test", app_id = "org.example.Test" })
	local player, film = open("small.mkv", nil, players({ memory = memory, sound_output = out, schedule = sockets.schedule, now_ms = support.now_ms }))
	see(player, 0)
	-- Until the sound is there as well, which has to be read first.
	player:play()
	wait_for(function() return select(2, player:get_current_frame()) > 0.1 end)
	for _ = 1, 3 do
		player:pause()
		local _, stood = player:get_current_frame()
		local before = support.now_ms()
		player:play()
		wait_for(function() return select(2, player:get_current_frame()) > stood + 0.05 end)
		local took = support.now_ms() - before
		assert(took < 500, "it goes on after " .. took .. " ms")
	end
	close(player, film)
	out:close()
end

return T
