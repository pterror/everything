-- What is live: the same tests for each implementation of live_media.LiveMedia, with sources that are made up.
local live = require("media.live_media")
local mixing = require("media.audio_mixing")
local neighbors = require("pdog_tests.neighbors")
local painting = require("media.rendering")
local support = ...
local memory, eq = support.memory, support.eq

local painter, mixer, near = require("pdog_tests.media_test_helpers")(support)
local WIDTH, HEIGHT = 40, 20

-- A picture that's red at the top left and green elsewhere; a tone of 500 Hz and half of 1. For so many seconds.
local IMPLS, CHECKS = {}, {}
function IMPLS.of_our_own(world)
	return function(seconds)
		local film = { duration_seconds = seconds, sound_tracks = { { sound = { discriminator = "amplified", input = { discriminator = "tone", frequency_hz = 500 }, gain = 0.5 } } }, subtitle_tracks = {}, chapters = {}, metadata_tags = {},
			image = { discriminator = "sequence", parts = { { duration_seconds = 100, input = { discriminator = "overlaid", below = { discriminator = "cropped", input = { discriminator = "color", color = { red = 0, green = 1, blue = 0, opacity = 1 } }, left_px = 0, top_px = 0, width_px = WIDTH, height_px = HEIGHT },
				above = { discriminator = "cropped", input = { discriminator = "color", color = { red = 1, green = 0, blue = 0, opacity = 1 } }, left_px = 0, top_px = 0, width_px = WIDTH / 2, height_px = HEIGHT / 2 } } } } } }
		return assert(require("media.rendered_live_media")({ event_loop = world.tools, memory = memory, renderer = painter(world), mixer = mixer(world) }, film, { frames_per_second = 20, samples_per_second = 16000, channels = 2 }))
	end
end
function CHECKS.comes_as_it_happens(world, of)
	local source, count, next_sample, begun, most_ahead = of(1.5), 0, 0, support.now_ms(), 0
	local wrong
	world.value(function(told)
		return source.receive({ on_image = function(now)
			local image, at = now.image, now.timestamp_seconds
			count = count + 1
			most_ahead = math.max(most_ahead, at - (support.now_ms() - begun) / 1000)
			local function color(x, y) return image.rgba_values:get((y * WIDTH + x) * 4) / 65535, image.rgba_values:get((y * WIDTH + x) * 4 + 1) / 65535 end
			local red, green = color(2, 2)
			if red < 0.98 or green > 0.02 then wrong = ("top left: %g %g"):format(red, green) end
			red, green = color(2, HEIGHT - 3)
			if red > 0.02 or green < 0.98 then wrong = ("bottom left: %g %g"):format(red, green) end
		end, on_sound = function(now)
			local samples, at = now.samples, now.timestamp_seconds
			near(at * 16000, next_sample, 0.01, "a gap")
			for i = 0, samples.sample_count - 1, 5 do
				local value = 0.5 * math.sin(2 * math.pi * 500 * (next_sample + i) / 16000)
				if math.abs(samples.interleaved_samples:get(i * 2 + 1) - value) > 1e-3 then wrong = ("sample %d: %g and not %g"):format(next_sample + i, samples.interleaved_samples:get(i * 2 + 1), value) end
			end
			next_sample = next_sample + samples.sample_count
		end, on_samples_lost = function(one) if one.media_kind == "images" then count = count + 1 end end }, told)
	end)
	eq(wrong, nil)
	near(count, 30, 2)
	near(next_sample, 24000, 1100)
	-- Not all at once, and not before it's time.
	assert(support.now_ms() - begun > 800, "it came too soon")
	assert(most_ahead < 0.6, most_ahead)
end
function CHECKS.is_stopped(world, of)
	eq(world.ask(function(told)
		local running
		running = of(100).receive({ on_image = function() running.cancel() end, on_sound = nil, on_samples_lost = function() end }, told)
		return running
	end).discriminator, "stopped")
end

-- What happens now can be changed as any picture.
function CHECKS.the_newest_picture(world, of)
	local source, ended = of(100), nil
	local newest = live.create_latest_image_source(world.tools, source, function(result) ended = result end)
	local picture = { discriminator = "flipped", direction = "horizontal", input = { discriminator = "source", source = newest.image_source } }
	local image = world.value(function(told) return painting.render_image({ event_loop = world.tools, memory = memory, renderer = painter(world) }, { image = picture, scale = 1, position_seconds = 7 }, told) end)
	near(image.rgba_values:get(4 * (WIDTH - 3)) / 65535, 1, 0.02)
	near(image.rgba_values:get(4 * 3) / 65535, 0, 0.02)
	newest.operation.cancel()
	world.run(function() return ended end)
	eq(ended.discriminator, "stopped")
	-- The last one stays.
	eq(world.ask(function(told) return newest.image_source.read_image(0, told) end).discriminator, "done")
end
function CHECKS.is_kept(world, of)
	local source = of(100)
	local progressed = false
	local both = world.value(function(told)
		local keeping = live.record_to_memory({ event_loop = world.tools, memory = memory }, source, { max_duration_seconds = 60, max_bytes = 2 ^ 28 }, told)
		keeping.subscribe_to_progress(function(progress)
			if progress.completed_count >= 1 and not progressed then
				progressed = true
				keeping.finish()
			end
		end)
		return keeping
	end)
	local film = both.value
	assert(film.duration_seconds >= 1 and film.duration_seconds < 3, film.duration_seconds)
	eq(film.frames_per_second, 20)
	local samples = world.value(function(told) return mixing.mix_sound({ event_loop = world.tools, memory = memory, mixer = mixer(world) }, { sound = film.sound_tracks[1].sound, samples_per_second = 16000, channels = 1, first_sample = 8, sample_count = 8000 }, told) end)
	near(samples.interleaved_samples:get(0), 0.5 * math.sin(2 * math.pi * 500 * 8 / 16000), 1e-3)
	near(samples.interleaved_samples:get(7999), 0.5 * math.sin(2 * math.pi * 500 * 8007 / 16000), 1e-3)
	local image = world.value(function(told) return painting.render_image({ event_loop = world.tools, memory = memory, renderer = painter(world) }, { image = film.image, scale = 1, position_seconds = 0.5 }, told) end)
	near(image.rgba_values:get(0) / 65535, 1, 0.02)
	-- Only as much as there's room for.
	both = world.value(function(told) return live.record_to_memory({ event_loop = world.tools, memory = memory }, source, { max_duration_seconds = 60, max_bytes = 50000 }, told) end)
	eq(both.data_losses[1].reason, "there's no more room for it")
	both = world.value(function(told) return live.record_to_memory({ event_loop = world.tools, memory = memory }, source, { max_duration_seconds = 0.5, max_bytes = 2 ^ 28 }, told) end)
	near(both.value.duration_seconds, 0.5, 1e-6)
	eq(#both.data_losses <= 1, true)
end
return neighbors.each(support, IMPLS, CHECKS)
