-- Recording what is live: the same tests for each implementation of recording.Recorder, with sources that are made up. What they make is opened by FFmpeg, as the library.
-- With RECORD_INTO in the environment it's what one of these tests runs: it records into this folder, and kills itself in the middle.
local images = require("media.pixel_buffer")
local mixing = require("media.audio_mixing")
local neighbors = require("pdog_tests.neighbors")
local painting = require("media.rendering")
local pieces = require("media.file_destinations")
local recording = require("media.recording")
local results = require("results")
local wav = require("media.wav")
local support = ...
local memory, eq = support.memory, support.eq

local RATE, PICTURES = 16000, 20
local painter, mixer, near = require("pdog_tests.media_test_helpers")(support)
-- Red says which picture of ten it is; a tone of 500 Hz and half of 1.
local function live(world, seconds)
	local parts = {}
	-- It changes in the middle between two pictures, so that rounding doesn't matter.
	for i = 0, seconds * PICTURES do parts[i + 1] = { duration_seconds = (i == 0 and 0.5 or 1) / PICTURES, input = { discriminator = "cropped", input = { discriminator = "color", color = { red = i % 10 / 10, green = 1, blue = 0, opacity = 1 } }, left_px = 0, top_px = 0, width_px = 40, height_px = 20 } } end
	local film = { duration_seconds = seconds, image = { discriminator = "sequence", parts = parts }, sound_tracks = { { sound = { discriminator = "amplified", input = { discriminator = "tone", frequency_hz = 500 }, gain = 0.5 } } }, subtitle_tracks = {}, chapters = {}, metadata_tags = {} }
	return assert(require("media.rendered_live_media")({ event_loop = world.tools, memory = memory, renderer = painter(world), mixer = mixer(world) }, film, { frames_per_second = PICTURES, samples_per_second = RATE, channels = 2 }))
end

-- They leave what else a check needs in world.with: a cutter for its files, and the extension of their names.
local IMPLS, CHECKS = {}, {}
function IMPLS.of_our_own(world)
	world.with = { cutter = wav.create_cutter(world.tools), file_extension = "wav" }
	return wav.create_recorder(world.tools, memory)
end
local function wanted(source, folder, more)
	local all = { live_media = source, folder = folder, segment_duration_seconds = 0.4, quality = { discriminator = "lossless" } }
	for name, value in pairs(more or {}) do all[name] = value end
	return all
end
local function open(world, file)
	return world.value(function(told) return world.library_opener(world.directory().path).video_opener.open_video(file, told) end).value.video
end

-- All pieces as one film, opened.
local function whole(world, folder)
	local all = world.value(function(told) return recording.list_segments(folder, told) end)
	local joined = world.value(function(told) return world.with.cutter.join({ files = all, destination = pieces.create_folder_destination({ folder = world.folder(world.directory().path), name = "whole" }) }, told) end)
	return open(world, joined.value), #all
end
local function samples(world, sound, rate, channels, count)
	return world.value(function(told) return mixing.mix_sound({ event_loop = world.tools, memory = memory, mixer = mixer(world) }, { sound = sound, samples_per_second = rate, channels = channels, first_sample = 0, sample_count = count }, told) end).interleaved_samples
end
local function red(world, picture, at) return world.value(function(told) return painting.render_image({ event_loop = world.tools, memory = memory, renderer = painter(world) }, { image = picture, scale = 1, position_seconds = at }, told) end).rgba_values:get(0) / 65535 end
-- That it's what live(…) gave, from its beginning.
local function check(world, recorder, own, seconds)
	near(own.duration_seconds, seconds, 0.06, "seconds")
	-- Where it was stopped, one of both can be a little ahead.
	local count = math.floor((seconds - 0.1) * RATE)
	local got = samples(world, own.sound_tracks[1].sound, RATE, 2, count)
	for i = 0, count - 1 do
		local value = 0.5 * math.sin(2 * math.pi * 500 * i / RATE)
		if math.abs(got:get(i * 2 + 1) - value) > 1e-3 then error(("sample %d is %g and not %g"):format(i, got:get(i * 2 + 1), value)) end
	end
	if not recorder.supports_images then return end
	local late, seen = 0, {}
	for i = 0, math.floor(seconds * PICTURES + 0.5) - 1 do seen[#seen + 1] = ("%.2f"):format(red(world, own.image, (i + 0.5) / PICTURES)) end
	for i = 0, math.floor(seconds * PICTURES + 0.5) - 1 do if math.abs(red(world, own.image, (i + 0.5) / PICTURES) - i % 10 / 10) > 0.01 then late = late + 1 end end
	-- Those that weren't painted in time, on a busy computer.
	assert(late <= seconds * PICTURES / 4, late .. " pictures aren't what they were: " .. table.concat(seen, " "))
end

function CHECKS.pieces_are_one_film_again(world, recorder)
	local folder, progress = world.folder(world.directory().path), 0
	local both = world.value(function(told)
		local running = recorder.record(wanted(live(world, 1.5), folder), told)
		running.subscribe_to_progress(function(now) progress = now.completed_count end)
		return running
	end)
	near(both.value.duration_seconds, 1.5, 0.06)
	eq(both.value.segment_count, 4)
	near(progress, 1.5, 0.06)
	if not recorder.supports_images then eq(both.data_losses[1].lost_item_description, "the pictures") end
	local own, count = whole(world, folder)
	eq(count, 4)
	check(world, recorder, own, 1.5)
end

function CHECKS.stopping_is_how_it_ends(world, recorder)
	local folder = world.folder(world.directory().path)
	local both = world.value(function(told)
		local running
		running = recorder.record(wanted(live(world, 60), folder, { segment_duration_seconds = 10 }), told)
		running.subscribe_to_progress(function(now) if now.completed_count > 0.7 then running.cancel() end end)
		return running
	end)
	assert(both.value.duration_seconds > 0.7 and both.value.duration_seconds < 5, both.value.duration_seconds)
	eq(both.value.segment_count, 1)
	check(world, recorder, (whole(world, folder)), both.value.duration_seconds)
end

-- A source that says all at once. what: a list of { picture = red } or { samples = count, value }, with at_seconds
local function scripted(world, what, ends_with)
	return { image_format = { width_px = 4, height_px = 2, frames_per_second = 10 }, sound_format = { channels = 1, samples_per_second = 1000 }, receive = function(on, told)
		return results.deliver_later(world.tools, function(result)
			for _, one in ipairs(what) do
				if one.samples then
					local all = mixing.create_samples(memory, 1000, 1, one.samples)
					for i = 0, one.samples - 1 do all.interleaved_samples:set(i, one.value) end
					if on.on_sound then on.on_sound({ samples = all, timestamp_seconds = one.at_seconds }) end
				elseif on.on_image then
					local image = images.create_image(memory, { left_px = 0, top_px = 0, width_px = 4, height_px = 2 })
					for i = 0, 7 do
						image.rgba_values:set(i * 4, one.picture * 65535)
						image.rgba_values:set(i * 4 + 3, 65535)
					end
					on.on_image({ image = image, timestamp_seconds = one.at_seconds })
				end
			end
			told(result)
		end, ends_with)
	end }
end

local SCRIPT = { { at_seconds = 0, samples = 300, value = 0.25 }, { at_seconds = 0, picture = 0.2 }, { at_seconds = 0.2, picture = 0.4 }, { at_seconds = 0.9, picture = 0.6 }, { at_seconds = 0.8, samples = 400, value = 0.5 } }

function CHECKS.what_did_not_come(world, recorder)
	local folder = world.folder(world.directory().path)
	local both = world.value(function(told) return recorder.record(wanted(scripted(world, SCRIPT, results.success_without_value), folder, { segment_duration_seconds = 0.5 }), told) end)
	near(both.value.duration_seconds, 1.2, 1e-6)
	eq(both.value.segment_count, 3)
	local own = whole(world, folder)
	local got = samples(world, own.sound_tracks[1].sound, 1000, 1, 1200)
	for i = 0, 1199 do near(got:get(i), i < 300 and 0.25 or i < 800 and 0 or 0.5, 1e-6, "sample " .. i) end
	-- The one before stays, also from one piece to the next.
	if recorder.supports_images then for i, value in ipairs({ 0.2, 0.2, 0.4, 0.4, 0.4, 0.4, 0.4, 0.4, 0.4, 0.6, 0.6, 0.6 }) do near(red(world, own.image, (i - 0.5) / 10), value, 0.001, "picture " .. i) end end
end

function CHECKS.what_breaks_in_the_middle(world, recorder)
	local folder = world.folder(world.directory().path)
	local both = world.value(function(told) return recorder.record(wanted(scripted(world, SCRIPT, results.failed("the cable")), folder), told) end)
	near(both.value.duration_seconds, 1.2, 1e-6)
	local why
	for _, loss in ipairs(both.data_losses) do if loss.lost_item_description:find("^what came after") then why = loss.reason end end
	eq(why, "the cable")
	near((whole(world, folder)).duration_seconds, 1.2, 0.06)
	-- What is there already isn't replaced.
	eq(world.ask(function(told) return recorder.record(wanted(scripted(world, SCRIPT, results.success_without_value), folder), told) end).discriminator, "failed")
	eq(world.ask(function(told) return recorder.record(wanted(scripted(world, {}, results.success_without_value), world.folder(world.directory().path)), told) end).discriminator, "failed")
	-- With one missing, only those before it belong together.
	for _, one in ipairs(world.value(function(told) return results.list_all_ignoring_data_losses(folder.list, told) end)) do if one.name:find("^000002") then world.value(one.remove) end end
	eq(#world.value(function(told) return recording.list_segments(folder, told) end), 1)
end

function CHECKS.killed_in_the_middle(world, recorder)
	local own = world.directory()
	local ok, printed = support.run(100, "env", "RECORD_INTO=" .. own.path, support.root .. "/bin/luajit", support.root .. "/lua/pdog_tests/run.lua", "media_recording", "until_killed")
	-- Not even a line about its test: it had no time.
	assert(not ok and not printed:find("FAIL") and not printed:find("passed"), printed)
	local film, count = whole(world, world.folder(own.path))
	assert(count >= 3, count)
	check(world, recorder, film, count * 0.4)
end

local is_told, into = support.run(10, "printenv", "RECORD_INTO")
if is_told then return neighbors.each(support, { here = IMPLS.of_our_own }, { until_killed = function(world, recorder)
	local c = support.libc
	world.value(function(told)
		local running = recorder.record(wanted(live(world, 60), world.folder(into)), told)
		running.subscribe_to_progress(function() if support.files.read_file(into .. "/000003." .. world.with.file_extension) then c.kill(c.getpid(), c.SIGKILL) end end)
		return running
	end)
end }) end

return neighbors.each(support, IMPLS, CHECKS)
