-- What plays audio and video for all windows, and what is shown of the sound: one thing plays at a time, and the desktop's media keys reach it.
--
--   media_playback(app_settings, get_path_from_address, log_message, file_system, memory_allocator, event_loop, get_current_unix_seconds, find_app_folder_path, get_storage_properties, connect_dbus, open_video, play_video, sound_output_device, runtime_folder_path, lock_directory_exclusively) -> MediaPlayback. get_path_from_address(at): the path of a file of this computer's disks, or nil
local file_systems = require("files.file_system")
local memories = require("bind.memory")
local results = require("results")
local app_folders = require("files.app_folders")
local indexed_source = require("search.indexed_source")
local service = require("dbus.service")
local media_sources = require("video.media_source")
local video_readers = require("video.video_reader")
local video_player = require("video.video_player")
local sound_output = require("audio_io.sound_output")
local abilities = require("computer.platform_interface")
local film_facts = require("video.container_metadata")
local film_ways = require("pdog.viewers.video")
local create_mpris_cover_art_files = require("pdog.mpris_cover_art")
local moving_levels = require("pdog.audio_level_animation")
local one_playing = require("pdog.exclusive_playback")
local own_settings = require("pdog.settings")
local playing_here = require("pdog.inline_playback")
local sound_peaks_module = require("pdog.sound_peaks")
local sound_spectrograms = require("pdog.sound_spectrograms")
local spectrogram_ways = require("pdog.viewers.spectrogram")

--: MediaPlayback = {
--:   playback_stage = one_playing.Stage,
--:   playback_volumes = film_ways.Volumes,
--:   read_film_container_metadata = Function({ String, Function({ Optional(film_facts.ContainerMetadata) }, {}) }, {}),
--:   get_sound_visualization_display = Function({}, { moving_levels.Display }),
--:   show_sound_visualization = Function({ String }, {}),
--:   sound_peak_service = sound_peaks_module.Service,
--:   sound_tile_voices = playing_here.Voices,
--:   spectrogram_tile_service = sound_spectrograms.Service,
--:   get_spectrogram_appearance = Function({}, { String, String }),
--:   spectrogram_views = spectrogram_ways.Spectrograms,
--:   delete_cover_art_directory = Function({}, {}),
--: }
return function(app_settings, get_path_from_address, log_message, file_system, memory_allocator, event_loop, get_current_unix_seconds, find_app_folder_path, get_storage_properties, connect_dbus, open_video, play_video, sound_output_device, runtime_folder_path, lock_directory_exclusively)
	--: is(app_settings, own_settings.Settings); is(get_path_from_address, Function({ String }, { Optional(String) })); is(log_message, Function({ String }, {}))
	--: is(file_system, file_systems.FileSystem); is(memory_allocator, memories.Memory); is(event_loop, results.EventLoop); is(get_current_unix_seconds, Function({}, { Number })); is(find_app_folder_path, Function({ app_folders.AppFolderKind }, { Optional(String), Optional(String) })); is(get_storage_properties, indexed_source.GetStorageProperties); is(connect_dbus, Optional(Function({ OneOf("session", "system") }, { service.Bus }))); is(open_video, Function({ media_sources.MediaSource, video_readers.VideoOpenedCallback }, {})); is(play_video, Function({ video_readers.OpenVideo, Optional(video_player.PlayerOptions) }, { video_player.Player })); is(sound_output_device, sound_output.SoundOutput); is(runtime_folder_path, Optional(String)); is(lock_directory_exclusively, Optional(Function({ String }, { Optional(Function({}, {})) })))
	--: returns(MediaPlayback)
	local on_disk = { path_of = get_path_from_address }
	local cache = find_app_folder_path("cache")
	-- What a film's container says (video.container_metadata), of a file of the disk.
	local function film_facts(at, told)
		local path = on_disk.path_of(at)
		local file = path and file_system.open_file_for_reading(path)
		local size = file and file:size()
		if not file or not size then
			if file then file:close() end
			return told(nil)
		end
		require("video.container_metadata").read_metadata(size, function(from, count, give)
			local view = file:read_at(from, count)
			give(view and view:text(0, view:size()) or "")
		end, function(found)
			file:close()
			told(found)
		end)
	end
	-- The sound's settings. The output multiplies everything by the master volume, also what plays already.
	local function sound_now() return app_settings.now().sound end
	local volumes = { first = function() return sound_now().default_volume_percent.value / 100 end, master = function() return sound_now().master_volume_percent.value / 100 end,
		set_master = function(volume) app_settings.change({ sound_now().master_volume_percent.create_change(math.floor(volume * 100 + 0.5)) }) end,
		set_first = function(volume) app_settings.change({ sound_now().default_volume_percent.create_change(math.floor(volume * 100 + 0.5)) }) end }
	--: is(volumes, film_ways.Volumes)
	if sound_output_device then
		app_settings.follow(function(now)
			sound_output_device:set_master_volume(now.sound.master_volume_percent.value / 100)
			return {}
		end)
	end
	local stage = require("pdog.exclusive_playback").new()
	local bus = connect_dbus
	-- Cover art for the desktop goes into XDG_RUNTIME_DIR, which is in memory and only this user's.
	local provide_cover_art_file, delete_own_cover_art_directory = nil, nil
	--: is(provide_cover_art_file, Optional(Function({ String, Function({ String, Function({}, {}) }, {}) }, {}))); is(delete_own_cover_art_directory, Optional(Function({}, {})))
	if runtime_folder_path and lock_directory_exclusively then
		local encode_jpeg, png_encoder = require("image.jpeg_encoder").create_jpeg_encoder(memory_allocator), require("draw.png_encoder")(memory_allocator)
		local cover_art_encoded_image_cache = require("image.encoded_image_cache").create_cache({ event_loop = event_loop, encode_jpeg = function(image, pause) return encode_jpeg(image, pause) end,
			encode_png = function(image, pause) return png_encoder.encode_image(image, { pause = pause }) end })
		provide_cover_art_file, delete_own_cover_art_directory = create_mpris_cover_art_files(open_video, cover_art_encoded_image_cache.encode_as_png, file_system.create_private_directories, file_system.list_directory, function(path, bytes)
			--: is(path, String); is(bytes, String)
			--: returns(Boolean)
			local new_file = file_system.create_private_file(path)
			if not new_file then return false end
			local is_file_written = new_file:write(memory_allocator.view(bytes))
			new_file:close()
			if not is_file_written then file_system.remove_file_or_link(path) end
			return is_file_written == true
		end, file_system.remove_file_or_link, file_system.remove_empty_directory, lock_directory_exclusively, runtime_folder_path .. "/pdog-cover-art", ("%.0f-%.0f"):format(get_current_unix_seconds(), event_loop.now_ms()))
	end
	require("pdog.startup.media_controls")({ stage = stage, path_of = on_disk.path_of, bus = bus and function() return bus("session") end or nil, wake = event_loop.schedule, now_ms = event_loop.now_ms, now_unix_seconds = get_current_unix_seconds, provide_cover_art_file = provide_cover_art_file })
	-- What moves with the sound that plays (pdog.audio_level_animation).
	local function sound_display()
		--: returns(moving_levels.Display)
		local now = sound_now()
		return { visualization_type = moving_levels.visualization_type_from_settings(now.visualization.value, now.spectrum_shape.value), bars = now.spectrum_bars.value, scale = now.spectrum_scale.value, fall_ms = now.spectrum_fall_ms.value, hold_ms = now.spectrum_hold_ms.value }
	end
	local function show_sound(kind)
		local visualization, shape = moving_levels.settings_of(kind)
		local now = sound_now()
		app_settings.change(shape and { now.visualization.create_change(visualization), now.spectrum_shape.create_change(shape) } or { now.visualization.create_change(visualization) })
	end
	local sound_peaks = require("pdog.sound_peaks").new({ open = open_video, files = file_system, memory = memory_allocator, place_of = get_storage_properties, cache = cache, most_bytes = function() return sound_now().max_waveform_cache_mebibytes.value * 1048576 end, now_unix_seconds = get_current_unix_seconds, log = log_message })
	local sound_voices = require("pdog.sound_voices")({ peaks = sound_peaks.wave, open = open_video, play = play_video, path_of = on_disk.path_of, facts = film_facts, first_volume = volumes.first, after = function() return sound_now().after_playing.value end, display = sound_display, show = show_sound })
	-- An audio file's spectrogram is another view in its window; its rows and colors are the settings'.
	local spectrogram_tiles = require("pdog.sound_spectrograms").new({ memory = memory_allocator, now_ms = event_loop.now_ms, wake = event_loop.schedule })
	local function spectrogram_look()
		local now = sound_now()
		return now.spectrogram_scale.value, now.spectrogram_colors.value
	end
	local spectrograms = require("pdog.viewers.spectrogram")({ tiles = spectrogram_tiles, look = spectrogram_look, path_of = on_disk.path_of, peaks_of = sound_peaks.of, view_of = function()
		local one = app_settings.now().default_view["audio"]
		return one and one.value
	end })
	app_settings.follow(function()
		spectrograms.restyle()
		return {}
	end)
	local function delete_cover_art_directory()
		--: returns()
		if delete_own_cover_art_directory then delete_own_cover_art_directory() end
	end
	local out = { delete_cover_art_directory = delete_cover_art_directory, playback_stage = stage, playback_volumes = volumes, read_film_container_metadata = film_facts, get_sound_visualization_display = sound_display, show_sound_visualization = show_sound,
		sound_peak_service = sound_peaks, sound_tile_voices = sound_voices, spectrogram_tile_service = spectrogram_tiles, get_spectrogram_appearance = spectrogram_look, spectrogram_views = spectrograms } --: is(out, MediaPlayback)
	return out
end
