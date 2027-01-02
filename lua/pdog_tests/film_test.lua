-- Films by video.video_reader: each picture and each sample exactly, whichever way one came to it. FFmpeg runs in locked processes, as for a program.
--
-- The films in data/tests/film/ were made with FFmpeg from nothing that is somebody's. Unless said otherwise, picture n has the
-- brightness 16 + 4n, has 64x48 pixels and is seen at n / 24 seconds. Most have pictures that need later ones (B-frames).
--   small.mkv: lua/pdog_tests/ffmpeg_test.lua describes it
--   late.ts: begins 26 hours after 0; with a sound
--   uneven.mp4: without pictures 20 to 30, 3, 10, 17 and so on; those before a key frame can need the time before it
--   counted.avi: only says in which order the pictures are read; rare.vob: only says the time of some pictures
--   long.ogg: 4 seconds of a tone that rises, 8000 Hz. cover.flac: 1.5 seconds of the same, with a red picture of 16x8 that belongs to it
--   half.mov: 32x16, half transparent. premultiplied.mov: the same, with colors that are already multiplied by their alpha.
--   turned.mp4: 48x32, with pixels 4:3 as wide as high, to be turned. odd.mov: says that its colors are number 13 of ITU-T H.273,
--   which is reserved. A damaged ProRes film said so, and FFmpeg 9.1 ended the process when it converted the picture.
--   texts.mkv: 200 seconds of nothing; its first subtitles are lines 0 to 39, line n from 5n + 1 for 2 seconds, or for
--   8 if it ends with 0; its second ones have styles. texts.mp4: the same without the second ones; there, no two lines overlap.
--   comb.mkv: 12 interlaced pictures of 96x48, 25 a second, the even lines first: a bright bar 16 wide, whose left edge is at 4 + 3k in half k.
--   drawn.mkv: 20 seconds of gray, 720x400, whose black edges were cut off, as its subtitles are for 720x576: number n of 0 to 3 has 40 + n by 20 pixels,
--   red with an edge of half transparent white, at 100 + 10n, 476; the last one has a second picture at 300, 50. The first subtitles are Blu-ray's, from 2n for
--   1.5 seconds, the others DVD's, from 2n + 1 for 2 seconds; that has one picture for both of the last. when.ivf: its second picture has a time of 2^60 and more, which no Number holds exactly.
local films = require("video.video_reader")
local ass_events = require("video.ass_events")
local support = ...
local eq, memory, c = support.eq, support.memory, support.libc

local locked_process_harness = require("pdog_tests.locked_process_test_harness")(support)
local sockets, signal, started, wait = locked_process_harness.socket_event_loop, locked_process_harness.signal_process, locked_process_harness.started_processes, locked_process_harness.wait_for_answer
local fail, idle = locked_process_harness.raise_error, locked_process_harness.idle_socket
local function read_file(path) return (support.files.read_file(path)) end
local open_film = films({ files = support.files, memory = memory, root = support.root, event_loop = sockets, now_ms = support.now_ms, start_process = locked_process_harness.start_process })

local function open(name)
	return assert(wait(function(done) open_film({ path = support.root .. "/data/tests/film/" .. name }, done) end))
end
-- The size of the video, converted to 32-bit pixels.
local OWN_SIZE = { output_size = nil, can_return_planes = false }
local function picture(film, at, size) return wait(function(done) film:read_frame_at(at, { output_size = size, can_return_planes = false }, done) end) end
local function after(film, shown) return wait(function(done) film:read_next_frame(shown, OWN_SIZE, done) end) end
local function before(film, shown) return wait(function(done) film:read_previous_frame(shown, OWN_SIZE, done) end) end
local function sound(film, from, count) return assert(wait(function(done) film:read_samples(1, from, count, done) end)) end

-- Which picture it is.
local function which(shown)
	local light = shown.pixels:get(24 * shown.width + 32) % 256
	return math.floor(light * 219 / 255 / 4 + 0.5)
end

local function near(a, b, most) return math.abs(a - b) <= most end

local T = {}

-- All pictures by playing, then the same by jumping, backwards and by their number, each in a film that was just opened.
for name, wanted in pairs({ ["small.mkv"] = {}, ["late.ts"] = {}, ["counted.avi"] = {}, ["rare.vob"] = {},
	["uneven.mp4"] = { count = 31, is_uneven = true } }) do
	T["the_same_pictures_whichever_way_" .. name:gsub("%W", "_")] = function()
		local film = open(name)
		local all, shown = {}, picture(film, 0)
		while shown do
			all[#all + 1] = shown
			shown = after(film, shown)
		end
		film:close()
		eq(#all, wanted.count or 48)
		local rate = name == "small.mkv" and 24000 / 1001 or 24
		for i, one in ipairs(all) do
			-- Matroska has whole milliseconds, late.ts and rare.vob begin with their sound or the first time that they say.
			assert(near(one.timestamp_seconds - all[1].timestamp_seconds, which(one) / rate, 0.0011), name .. ": picture " .. which(one) .. " is seen at " .. one.timestamp_seconds)
			if not wanted.is_uneven then eq(which(one), i - 1) end
			local next_one = all[i + 1]
			if next_one then
				assert(near(one.duration_seconds, next_one.timestamp_seconds - one.timestamp_seconds, 1e-6))
				assert(which(next_one) > which(one))
			end
		end
		local function same(got, i, how)
			assert(got, name .. ": none by " .. how)
			eq(got.timestamp_seconds, all[i].timestamp_seconds, how .. " to " .. i)
			eq(which(got), which(all[i]), how .. " to " .. i)
		end

		film = open(name)
		local place = 1
		for _ = 1, 30 do
			place = (place * 29 + 7) % #all + 1
			local one = all[place]
			same(picture(film, one.timestamp_seconds), place, "its time")
			same(picture(film, one.timestamp_seconds + 0.9 * one.duration_seconds), place, "a time in it")
			local key = wait(function(done) film:read_key_frame_at_or_before(one.timestamp_seconds, OWN_SIZE, done) end)
			assert(key.timestamp_seconds <= one.timestamp_seconds, "a key frame before it")
		end
		film:close()

		film = open(name)
		eq(wait(function(done) film:count_frames(done) end), #all)
		eq(film.video_track.frame_count, #all)
		for _, i in ipairs({ #all, 1, 14, 13 }) do same(wait(function(done) film:read_frame_number(i - 1, OWN_SIZE, done) end), i, "its number") end
		local none, why = wait(function(done) film:read_frame_number(#all, OWN_SIZE, done) end)
		eq(none, nil)
		eq(why, "there is no frame " .. #all)

		shown = picture(film, 1e6)
		for i = #all, 1, -1 do
			same(shown, i, "going back")
			shown = before(film, shown)
		end
		eq(shown, nil)
		same(picture(film, -5), 1, "a time before all")
		film:close()
	end
end

T.what_is_in_a_film = function()
	local film = open("small.mkv")
	eq(film.video_track.width, 64)
	eq(film.video_track.height, 48)
	eq(film.video_track.codec_name, "h264")
	eq(film.video_track.rotation_degrees_clockwise, 0)
	assert(near(film.video_track.frames_per_second, 24000 / 1001, 1e-9))
	eq(film.duration_seconds, 2.002)
	eq(#film.sound_tracks, 1)
	eq(film.sound_tracks[1].samples_per_second, 8000)
	eq(film.sound_tracks[1].channels, 1)
	eq(film.sound_tracks[1].language, "ger")
	eq(film.subtitle_tracks[1].codec_name, "subrip")
	eq(assert(wait(function(done) film:read_subtitle_lines(1, 1, 1.5, done) end))[1].text, "Second")
	eq(film.chapters[2].title, "Down")
	eq(film.chapters[2].start_seconds, 1)
	eq(film.metadata_tags.title, "A small film")
	-- With both signs that FFmpeg writes a backslash before.
	eq(film.metadata_tags.artist, "nobody; really=")
	eq(film.cover_image_size, nil)
	eq(film.problem_count, 0)
	assert(not pcall(function() film:read_cover_image(nil, fail) end))
	film:close()
end

T.its_size_and_what_it_covers = function()
	local film = open("turned.mp4")
	eq(film.video_track.width, 64)
	eq(film.video_track.height, 32)
	eq(film.video_track.rotation_degrees_clockwise, 270)
	local small = picture(film, 0, { width = 10, height = 7 })
	eq(small.width, 10)
	eq(small.pixels:size(), 70)
	for _, wrong in ipairs({ { width = 0, height = 1 }, { width = 1.5, height = 1 }, { width = 1e6, height = 1e6 } }) do
		assert(not pcall(function() film:read_frame_at(0, { output_size = wrong, can_return_planes = false }, fail) end))
	end
	film:close()
	film = open("half.mov")
	-- 0x804020 at half its strength.
	local straight = picture(film, 0)
	eq(straight.pixels:get(100), 0x7f402010)
	eq(straight.has_alpha, true)
	film:close()
	film = open("premultiplied.mov")
	local premultiplied = picture(film, 0)
	eq(premultiplied.pixels:get(100), 0x7f402010)
	eq(premultiplied.has_alpha, true)
	film:close()
end

T.samples_whichever_way = function()
	local film = open("long.ogg")
	local all = sound(film, 0, 32000)
	for i = 0, 31999, 97 do assert(near(all:get(i), 0.5 * math.sin(300 * (i / 8000) ^ 2), 0.2), "sample " .. i) end
	film:close()
	film = open("long.ogg")
	for _, from in ipairs({ 30000, 9000, 9100, 123, 21000, 0 }) do
		local some = sound(film, from, 100)
		for i = 0, 99 do assert(near(some:get(i), all:get(from + i), 1e-5), "sample " .. from + i) end
	end
	local past = sound(film, 31990, 1000)
	eq(past:get(500), 0)
	eq(film.sound_tracks[1].duration_seconds, 4)
	film:close()

	-- Sample n is n / 32768.
	film = open("small.mkv")
	for _, from in ipairs({ 12000, 100, 5000 }) do
		local some = sound(film, from, 500)
		for i = 0, 499 do eq(some:get(i) * 32768, from + i) end
	end
	film:close()
end

T.the_picture_that_belongs_to_a_sound = function()
	local film = open("cover.flac")
	eq(film.video_track, nil)
	eq(film.metadata_tags.title, "Sweep")
	eq(film.cover_image_size.width, 16)
	local cover = wait(function(done) film:read_cover_image(nil, done) end)
	eq(cover.width, 16)
	eq(cover.height, 8)
	eq(cover.pixels:get(20), 0xffff0000)
	assert(near(sound(film, 8000, 1):get(0), 0.5 * math.sin(300), 1e-3))
	film:close()
end

T.what_is_no_film = function()
	local function refused(from, words)
		local film, why = wait(function(done) open_film(from, done) end)
		eq(film, nil)
		assert(why:find(words, 1, true), why)
	end
	refused({ path = "/nowhere/film.mkv" }, "cannot open /nowhere/film.mkv")
	refused({ path = support.root }, "")
	refused({ bytes = "" }, "it's empty")
	refused({ bytes = ("no film at all, "):rep(1000) }, "this file can't be read")
end

local function lines(film, n, from, to) return wait(function(done) film:read_subtitle_lines(n, from, to, done) end) end
-- "0 1 2" for these lines of texts.mkv.
local function which_lines(film, from, to)
	local names = {}
	for i, line in ipairs(assert(lines(film, 1, from, to))) do names[i] = assert(line.text:match("^Line (%d+)$")) end
	return table.concat(names, " ")
end

T.lines_of_subtitles = function()
	local film = open("texts.mkv")
	eq(film.subtitle_tracks[1].language, "ger") eq(film.subtitle_tracks[1].is_text, true) eq(film.subtitle_tracks[2].title, "Styled")
	eq(which_lines(film, 0, 1), "")
	eq(which_lines(film, 0, 12), "0 1 2")
	-- One is seen from its first moment to before its last.
	eq(which_lines(film, 9, 11), "")
	eq(which_lines(film, 8.999, 11.001), "0 2")
	-- On, far on, back, and all.
	eq(which_lines(film, 12, 30), "2 3 4 5")
	eq(which_lines(film, 158, 162), "30 32")
	eq(which_lines(film, 58, 58.5), "10")
	eq(which_lines(film, 199, 1000), "")
	local all = assert(lines(film, 1, -5, 1e9))
	eq(#all, 40)
	for i, line in ipairs(all) do
		assert(near(line.start_seconds, (i - 1) * 5 + 1, 1e-9) and near(line.duration_seconds, (i - 1) % 10 == 0 and 8 or 2, 1e-9))
		eq(#line.text_runs, 2) eq(line.text_runs[2].italic, true) eq(line.text_runs[2].text, tostring(i - 1)) eq(line.numpad_alignment, 2)
	end
	-- The second ones, asked for at the same time as pictures.
	local came = {}
	film:read_subtitle_lines(2, 0, 10, function(found, why) came.lines = assert(found, why) end)
	film:read_frame_at(100, OWN_SIZE, function(shown, why) came.picture = assert(shown, why) end)
	wait(function(done) film:read_subtitle_lines(1, 0, 1, done) end)
	wait(function(done) film:read_frame_at(1, OWN_SIZE, done) end)
	wait(function(done) film:read_subtitle_lines(2, 0, 1, done) end)
	eq(#came.lines, 3) eq(came.picture.timestamp_seconds, 100)
	eq(came.lines[1].text, "Plain, with slanted and blue\nsecond")
	-- As the style says.
	eq(came.lines[2].numpad_alignment, 1) eq(came.lines[2].text_runs[1].color, 0xffff0000) eq(came.lines[2].text_runs[1].bold, true)
	-- One that only has a drawing isn't text.
	eq(came.lines[3].text, "after")
	assert(not pcall(film.read_subtitle_lines, film, 3, 0, 1, fail))
	assert(not pcall(film.read_subtitle_lines, film, 1, 1, 0, fail))
	film:close()
	eq(film.problem_count, 0)

	film = open("texts.mp4")
	eq(film.subtitle_tracks[1].codec_name, "mov_text")
	eq(which_lines(film, 150, 163), "30 31 32")
	eq(which_lines(film, 2, 3), "0")
	film:close()
end

T.subtitles_in_a_file_of_their_own = function()
	local film = assert(wait(function(done)
		open_film({ bytes = "1\n00:00:05,500 --> 00:00:07,000\nA } \195\164\n\n2\n00:00:06,000 --> 00:00:08,000\n<b>two</b>\nlines\n\n" }, done)
	end))
	eq(film.video_track, nil) eq(#film.sound_tracks, 0)
	local found = assert(lines(film, 1, 0, 100))
	eq(#found, 2) eq(found[1].start_seconds, 5.5) eq(found[1].duration_seconds, 1.5)
	eq(found[1].text, "A } \195\164") eq(found[2].text, "two\nlines")
	eq(found[2].text_runs[1].bold, true) eq(found[2].text_runs[2].bold, false)
	film:close()
end

T.interlaced_films_have_no_comb = function()
	local film = open("comb.mkv")
	local function light(shown, x, y) return shown.pixels:get(y * shown.width + x) % 256 end
	local all, shown = {}, picture(film, 0)
	while shown do
		all[#all + 1] = shown
		shown = after(film, shown)
	end
	eq(#all, 12)
	for n, one in ipairs(all) do
		assert(near(one.timestamp_seconds, (n - 1) / 25, 0.0011))
		local left = 4 + 6 * (n - 1)
		for y = 0, 47 do
			-- The even lines are as they were. In the others, the bar was 3 pixels further.
			local most = y % 2 == 0 and 1 or 12
			for _, x in ipairs({ left - 2, left + 1, left + 14, left + 17 }) do
				local is_bar = x >= left and x < left + 16
				local wanted = is_bar and 214 or 28
				assert(near(light(one, x, y), wanted, most), ("picture %d at %d, %d: %d"):format(n - 1, x, y, light(one, x, y)))
			end
		end
	end
	-- The same whichever way one comes to it.
	local function same(got, n)
		eq(got.timestamp_seconds, all[n].timestamp_seconds)
		for i = 0, got.width * got.height - 1 do
			if got.pixels:get(i) ~= all[n].pixels:get(i) then error("picture " .. n .. " differs at " .. i) end
		end
	end
	for _, n in ipairs({ 12, 1, 7, 6, 11, 2 }) do same(picture(film, all[n].timestamp_seconds), n) end
	shown = picture(film, all[12].timestamp_seconds)
	for n = 11, 1, -1 do
		shown = before(film, shown)
		same(shown, n)
	end
	film:close()
end

-- A file of Blu-ray subtitles (libavformat/supdec.c, libavcodec/pgssubdec.c): count pictures of one color, each w by h, one every 2 seconds from 0 on.
local function blu_ray(count, w, h)
	local function two(n) return string.char(math.floor(n / 256), n % 256) end
	local parts = {}
	local function segment(seconds, kind, data) parts[#parts + 1] = "PG\0" .. string.char(math.floor(seconds * 90000 / 65536)) .. two(seconds * 90000 % 65536) .. "\0\0\0\0" .. string.char(kind) .. two(#data) .. data end
	local row = "\0" .. string.char(192 + math.floor(w / 256), w % 256, 1) .. "\0\0"
	local pixels = row:rep(h)
	for n = 0, count - 1 do
		segment(2 * n, 0x16, two(w) .. two(h) .. "\16" .. two(n) .. "\128\0\0\1\0\0\0\0\0\0\0\0")
		segment(2 * n, 0x14, "\0\0\1\81\240\90\255")
		segment(2 * n, 0x15, "\0\0\0\192\0" .. two(#pixels + 4) .. two(w) .. two(h) .. pixels)
		segment(2 * n, 0x80, "")
	end
	return table.concat(parts)
end

T.subtitles_that_are_pictures = function()
	local film = open("drawn.mkv")
	eq(film.subtitle_tracks[1].codec_name, "hdmv_pgs_subtitle") eq(film.subtitle_tracks[1].is_text, false)
	eq(film.subtitle_tracks[2].codec_name, "dvd_subtitle") eq(film.subtitle_tracks[2].is_text, false)
	local white = { 0x80808080, 0x88888888 }
	for track, edge in ipairs(white) do
		local found = assert(lines(film, track, 0, 20))
		eq(#found, 4)
		for i, line in ipairs(found) do
			local n = i - 1
			assert(near(line.start_seconds, 2 * n + track - 1, 0.0011))
			eq(line.text, "") eq(#line.text_runs, 0)
			local one = line.images[1]
			if n < 3 or track == 1 then
				eq(one.width, 40 + n) eq(one.height, 20) eq(#line.images, n == 3 and 2 or 1)
				assert(near(line.duration_seconds, track == 1 and 1.5 or 2, 0.0011))
				assert(near(one.left_fraction, (100 + 10 * n) / 720, 1e-6) and near(one.width_fraction, (40 + n) / 720, 1e-6))
				-- 88 lines are missing above.
				assert(near(one.top_fraction, (476 - 88) / 400, 1e-6) and near(one.height_fraction, 20 / 400, 1e-6))
				eq(one.pixels:size(), one.width * one.height)
				eq(one.pixels:get(0), edge) eq(one.pixels:get(one.width * 19 + 7), edge) eq(one.pixels:get(one.width * 2 - 1), edge)
				local red = one.pixels:get(one.width * 5 + 5)
				eq(math.floor(red / 65536), 0xffff - (track == 1 and 1 or 0)) eq(red % 65536, 0)
			end
		end
		local second = found[4].images[2]
		if track == 1 then
			assert(near(second.left_fraction, 300 / 720, 1e-6) and near(second.top_fraction, (50 - 88) / 400, 1e-6))
		end
	end
	-- Only those that are seen then, also after others were asked for.
	local function at(from, to)
		local names = {}
		for i, line in ipairs(assert(lines(film, 1, from, to))) do names[i] = line.images[1].width - 40 end
		return table.concat(names, " ")
	end
	eq(at(6.1, 7), "3") eq(at(1.6, 1.9), "") eq(at(1.4, 2.1), "0 1") eq(at(7.6, 20), "") eq(at(0, 0.1), "0")
	-- The next request, while the pixels are made.
	local first = film:read_subtitle_lines(1, 0, 20, function() error("it was canceled") end)
	first:cancel()
	eq(at(0, 20), "0 1 2 3")
	film:close()
	-- Too much to keep: an error, and the next question has its answer. A subtitle that says so many pixels has them all after decoding.
	local large = blu_ray(12, 4000, 2000)
	film = assert(wait(function(done) open_film({ bytes = large }, done) end))
	for _ = 1, 2 do
		local found, why = lines(film, 1, 0, 100)
		eq(found, nil) eq(why, "the subtitles are too large")
		local some = assert(lines(film, 1, 10, 13))
		eq(#some, 2) eq(some[1].start_seconds, 10) eq(some[2].start_seconds, 12) eq(some[1].images[1].width, 4000) eq(some[1].duration_seconds, 2)
	end
	film:close()
	-- Its data are damaged: what can be read is there, and the film goes on.
	local bytes = read_file(support.root .. "/data/tests/film/drawn.mkv")
	for seed = 1, 6 do
		local place = math.floor(#bytes * (0.3 + 0.1 * seed))
		film = wait(function(done) open_film({ bytes = bytes:sub(1, place) .. ("\255"):rep(40) .. bytes:sub(place + 41) }, done) end)
		if film then
			for track = 1, #film.subtitle_tracks do
				local found, why = lines(film, track, 0, 20)
				assert(found or type(why) == "string")
			end
			film:close()
		end
	end
end

T.subtitles_that_cant_be_read = function()
	local bytes = read_file(support.root .. "/data/tests/film/texts.mkv")
	-- Pictures instead of text.
	local film = assert(wait(function(done) open_film({ bytes = (bytes:gsub("S_TEXT/UTF8", "S_HDMV/PGS\0")) }, done) end))
	eq(film.subtitle_tracks[1].codec_name, "hdmv_pgs_subtitle") eq(film.subtitle_tracks[1].is_text, false) eq(film.subtitle_tracks[2].is_text, true)
	film:close()
	-- What isn't UTF-8 is missing, and the rest is there.
	local broken, count = bytes:gsub("Line (<i>7<)", "\255ine %1")
	eq(count, 1)
	film = assert(wait(function(done) open_film({ bytes = broken }, done) end))
	eq(which_lines(film, 30, 50), "6 8 9")
	eq(film.problem_count, 1) assert(near(film.problems[1].position_seconds, 36, 1e-9)) assert(film.problems[1].error_message:find("a subtitle can't be read", 1, true))
	film:close()
	-- Cut off.
	film = assert(wait(function(done) open_film({ bytes = bytes:sub(1, math.floor(#bytes / 2)) }, done) end))
	local found = assert(lines(film, 1, 0, 1000))
	assert(#found > 5 and #found < 40)
	film:close()
end

T.what_a_line_says = function()
	local styles = ass_events.parse_styles("[Script Info]\r\nWrapStyle: 2\r\n[V4+ Styles]\r\nFormat: Name, PrimaryColour, Bold, Italic, Alignment\r\n"
		.. "Style: Default,&H00FFFFFF,0,0,2\r\nStyle: Top,&H8000FF00,-1,0,8\r\nStyle: strange,,,\r\n; nothing\r\n[Fonts]\r\nStyle: Default,&H0,1,1,1\r\n")
	local function looks(text, style, others)
		local one = ass_events.parse_event("3,0," .. (style or "Default") .. ",,0,0,0,," .. text, others or styles)
		local out = {}
		for i, part in ipairs(one.text_runs) do
			out[i] = (part.bold and "b" or "") .. (part.italic and "i" or "") .. (part.underline and "u" or "") .. (part.strike and "s" or "")
				.. (part.color ~= 0xffffffff and ("%x"):format(part.color) or "") .. ":" .. part.text
		end
		return table.concat(out, "|"), one.numpad_alignment, one.text
	end
	local function is(text, looks_like, place, style, others)
		local found, its_place = looks(text, style, others)
		eq(found, looks_like) eq(its_place, place or 2)
	end
	is("a, b,c", ":a, b,c")
	is("", "")
	is("one\\Ntwo\\nthree\\hfour", ":one\ntwo\nthree\194\160four")
	is("one\\ntwo", ":one two", 2, "", ass_events.parse_styles(""))
	is("{\\i1}a{\\b1\\i0}b{\\u1\\s1}c{\\r}d", "i:a|b:b|bus:c|:d")
	is("{\\b700}a{\\b300}b{\\b}c", "b:a|:bc")
	is("a{\\b}b", "b7f00ff00:ab", 8, "Top")
	is("{\\rTop}a{\\r}b", "b7f00ff00:a|:b")
	is("{\\c&HFF&}a{\\1c&H00FF00&}b{\\c}c{\\2c&H0&\\3c&H1&}d", "ffff0000:a|ff00ff00:b|:cd")
	is("{\\an7}a{\\an1}b", ":ab", 7)
	is("{\\a6}a", ":a", 8) is("{\\a10}a", ":a", 5) is("{\\a4}a", ":a") is("{\\an0}a", ":a")
	is("{\\move(1,2,3,4)\\t(0,1,\\i1\\pos(3,4))\\fnArial\\blur3\\be1\\shad2}a", ":a")
	is("{a comment}a{\\p1}m 0 0 l 1 1{\\p0}b", ":ab")
	-- Braces that aren't closed, that are meant, and FFmpeg's sign after a backslash.
	is("a{b", ":a{b") is("\\{{}a\\}", ":{a}") is("\\\226\129\160N", ":\\N") is("a\\", ":a\\")
	is("a", ":a", 2, "Nobody")
	eq(ass_events.parse_event("nothing of the kind", styles).text, "nothing of the kind")
	-- SSA counts places in its own way, and has no transparency.
	local old = ass_events.parse_styles("[V4 Styles]\nFormat: Name, PrimaryColour, Alignment\nStyle: Default,255,6\n")
	is("a", "ffff0000:a", 8, "Default", old)
end

T.a_film_that_is_cut_off = function()
	local bytes = read_file(support.root .. "/data/tests/film/small.mkv")
	local film = assert(wait(function(done) open_film({ bytes = bytes:sub(1, math.floor(#bytes * 0.7)) }, done) end))
	local count, shown, why = 0, picture(film, 0), nil
	while shown do
		eq(which(shown), count)
		count = count + 1
		shown, why = after(film, shown)
	end
	eq(why, nil)
	assert(count > 12 and count < 40, count .. " pictures")
	eq(which(picture(film, 2)), count - 1)
	film:close()
end

T.colors_that_nobody_has_given_a_meaning = function()
	local film = open("odd.mov")
	local shown = assert(picture(film, 0))
	assert(shown.width > 0 and shown.height > 0)
	film:close()
end

T.a_time_that_cannot_be = function()
	local film = open("when.ivf")
	local shown = assert(picture(film, 0))
	eq(shown.timestamp_seconds, 0)
	-- An answer, whatever it is, and not one that ends the program or the process.
	after(film, shown)
	assert(picture(film, 0))
	eq(film.video_process.process:find_exit_error_message(), nil)
	film:close()
end

T.nothing_waits = function()
	local film = open("small.mkv")
	local process = started[#started]
	-- As it is for whoever asks when its disk doesn't answer.
	signal(process, c.SIGSTOP)
	local turns, shown = 0, nil
	local first = film:read_frame_at(1, OWN_SIZE, function(...) shown = ... end)
	local second_shown
	film:read_frame_at(0.5, OWN_SIZE, function(...) second_shown = ... end)
	local function turn()
		turns = turns + 1
		if turns < 20 then sockets.schedule(turn, support.now_ms() + 1) end
	end
	turn()
	local give_up = support.now_ms() + 30000
	while turns < 20 and support.now_ms() < give_up do idle:receive(16, 50) end
	eq(turns, 20)
	eq(shown, nil)
	-- Nobody hears of what was canceled.
	first:cancel()
	signal(process, c.SIGCONT)
	while not second_shown and support.now_ms() < give_up do idle:receive(16, 50) end
	eq(which(second_shown), 11)
	eq(shown, nil)
	film:close()
	assert(not pcall(function() film:read_frame_at(0, OWN_SIZE, fail) end))
end

T.what_dies_is_an_error_and_starts_anew = function()
	local film = open("small.mkv")
	eq(which(picture(film, 1)), 23)
	signal(started[#started], c.SIGSTOP)
	local got, why, is_done
	film:read_frame_at(0, OWN_SIZE, function(...)
		got, why = ...
		is_done = true
	end)
	signal(started[#started], c.SIGKILL)
	while not is_done do idle:receive(16, 50) end
	eq(got, nil)
	eq(why, "signal 9 ended it")
	eq(which(picture(film, 1)), 23)
	-- What was open at the end is closed with the film, also in the middle of something.
	film:read_frame_at(0, OWN_SIZE, fail)
	film:close()
	film:close()
end

return T
