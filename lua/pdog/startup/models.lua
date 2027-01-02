-- 3D models: how they're read and drawn, and what the settings allow them.
--
--   models({ look, settings, path_of }, file_system, memory_allocator, event_loop, read_image, model_drawing_gpu_process, read_3d_model, set_3d_model_limits) -> opening: model_3d.open_model, files: pdog.model_files, way: the Way for them; all nil if this computer can't draw them. limits(): model_limits of the settings
local file_systems = require("files.file_system")
local memories = require("bind.memory")
local results = require("results")
local media_sources = require("video.media_source")
local image_readers = require("image.image_reader")
local card_drawer = require("model_3d.card_drawer")
local model_reader = require("model_3d.model_reader")
local abilities = require("computer.platform_interface")
local avatar_motion = require("model_3d.avatar_motion")
local sliced_computations = require("pdog.startup.sliced_computations")
local declared_settings = require("pdog.settings_schema")
local model_files_of = require("pdog.model_files")
local openings = require("model_3d.open_model")
local way = require("pdog.viewer")
local looks = require("pdog.appearance")
local own_settings = require("pdog.settings")
local codec = require("web.codec")
local file_codec = require("files.file_codec")

--: Models = { opening = Optional(openings.Opening), files = Optional(model_files_of.ModelFiles), way = Optional(way.Viewer), limits = Function({}, { declared_settings.ModelLimits }) }
--: Options = { look = looks.Looks, settings = own_settings.Settings, path_of = Function({ String }, { Optional(String) }) }
--: is_data_type(Options)

return function(o, file_system, memory_allocator, event_loop, read_image, model_drawing_gpu_process, read_3d_model, set_3d_model_limits)
	--: is(o, Options)
	--: is(file_system, file_systems.FileSystem); is(memory_allocator, memories.Memory); is(event_loop, results.EventLoop); is(read_image, Function({ media_sources.MediaSource, image_readers.ImageReadOptions, image_readers.ImageReadCallback }, { image_readers.Request })); is(model_drawing_gpu_process, Optional(card_drawer.Card)); is(read_3d_model, Optional(Function({ media_sources.MediaSource, model_reader.ModelReadCallback }, { model_reader.Request }))); is(set_3d_model_limits, Optional(Function({ Number, Number }, {})))
	local look, on_disk = o.look, { path_of = o.path_of }
	local model_card, read_model = model_drawing_gpu_process, read_3d_model
	local function limits() return o.settings.now().model_limits end
	local function limit_models()
		if set_3d_model_limits then set_3d_model_limits(limits().max_reader_memory_mebibytes.value * 2 ^ 20, limits().max_read_seconds.value * 1000) end
	end
	limit_models()
	look.follow(limit_models)
	local model_files = model_card and read_model and model_files_of({ files = file_system, read_model = read_model, wake = event_loop.schedule })
	local run_in_slices = sliced_computations.create_run_in_slices(event_loop)
	local model_opening = model_card and model_files and openings({ memory = memory_allocator, schedule = event_loop.schedule,
		picture = function(from, done)
			local side = limits().max_texture_size_pixels.value
			read_image({ path = from.path, bytes = from.bytes, vector_image_scale = nil }, { max_output_size = { width = side, height = side } }, function(image) done(image, image and image.full_width, image and image.full_height) end)
		end,
		drawer = require("model_3d.card_drawer")({ memory = memory_allocator, card = model_card, schedule = event_loop.schedule, now_ms = event_loop.now_ms, run_computation_in_slices = run_in_slices,
			most_bytes = function() return limits().max_geometry_mebibytes.value * 2 ^ 20 end, longest_ms = function() return limits().max_draw_seconds_per_frame.value * 1000 end,
			most_textures = function() return limits().max_texture_memory_mebibytes.value * 2 ^ 20 end }) })
	local model_way = model_opening and model_files and require("pdog.viewers.model").new({ now_ms = event_loop.now_ms, avatar_animation_dependencies = { create_avatar_motion = avatar_motion, run_computation_in_slices = run_in_slices }, opener = require("pdog.opening_models")(codec.data_loss, file_codec.Range(codec.DATA_ONLY_ENDPOINT), { path_of = on_disk.path_of, opening = model_opening, files = model_files, set_of = function(path) return look.get_theme("model", path).model end }) })
	local out = { opening = model_opening, files = model_files, way = model_way, limits = limits } --: is(out, Models)
	return out
end
