-- Reads 3D models in a sandboxed process, and draws them on the graphics card in a process of their own (linux.gpu_process). That isn't the
-- process that draws the windows, because a model that takes too long ends its process. It starts with the first model.
local card_drawer = require("model_3d.card_drawer")
local card_writer = require("model_3d.card_writer")
local create_model_reader = require("model_3d.model_reader")
local descriptors = require("linux.descriptors")
local file_system = require("files.file_system")
local gpu_process = require("linux.gpu_process")
local media_source = require("video.media_source")
local memories = require("bind.memory")
local gpu_image_sharing = require("linux.gpu_image_sharing")

--: extends(card_writer.Writer, gpu_process.CommandWriter)
-- gpu_process_options: Without create_command_writer. initial_gpu: See select_gpu.
-- get_compositor_gpu: As in linux.gpu_process.
-- create_image_pool_for_exporter: For images that the process which draws the windows can paint from.
--: ModelSupportOptions = {
--:   gpu_process_options = gpu_process.GpuProcessOptions,
--:   create_shared_memory = Function({ Number }, { Optional(descriptors.SharedMemory), Optional(String) }),
--:   initial_gpu = String,
--:   get_compositor_gpu = Function({}, { Optional(Number), Optional(Number) }),
--:   create_image_pool_for_exporter = Function({ gpu_image_sharing.GpuImageExporter }, { card_drawer.SharedGpuImagePool }),
--:   model_files = file_system.FileSystem,
--:   reader_options = create_model_reader.ModelReaderOptions,
--: }
--: is_data_type(ModelSupportOptions)
-- read_3d_model(source, callback): The callback gets a model, which the receiver has to close, or nil and an error message for the user.
-- select_gpu(gpu): To be called with the graphics card that draws the windows, as in linux.gpu_process. Models are drawn on the same one,
--   or with the software driver if the CPU draws the windows or the graphics card can't be used.
-- set_3d_model_limits(max_memory_bytes, max_cpu_ms): For the models that are read from now on.
--: ModelSupport = {
--:   read_3d_model = Function({ media_source.MediaSource, create_model_reader.ModelReadCallback }, { create_model_reader.Request }),
--:   model_gpu_process = card_drawer.Card,
--:   select_gpu = Function({ String }, {}),
--:   set_3d_model_limits = Function({ Number, Number }, {}),
--: }

local M = {}

function M.create_model_support(options)
	--: is(options, ModelSupportOptions)
	--: returns(ModelSupport)
	local started_gpu_process, command_writer, window_gpu = nil, nil, options.initial_gpu
	--: is(started_gpu_process, Optional(gpu_process.GpuProcess)); is(command_writer, Optional(card_writer.Writer))
	local process_options, reader_options = options.gpu_process_options, options.reader_options
	local memory = process_options.memory
	-- For testing: a graphics card for models, whatever draws the windows.
	local model_gpu_override = process_options.getenv("MODELS_ON")
	local function find_model_gpu(gpu)
		--: is(gpu, String)
		--: returns(String)
		return model_gpu_override or gpu ~= "none" and gpu or "software"
	end
	local function get_gpu_process()
		--: returns(gpu_process.GpuProcess)
		if started_gpu_process then return started_gpu_process end
		local own_gpu_process = gpu_process.create_gpu_process({ pixel_row_blender = process_options.pixel_row_blender, c = process_options.c, memory = memory, architecture = process_options.architecture, root = process_options.root, socket_event_loop = process_options.socket_event_loop, now_ms = process_options.now_ms, log = process_options.log, files = process_options.files,
			getenv = process_options.getenv, get_shader_cache_path = process_options.get_shader_cache_path, on_unusable = function(error_message, has_drawn)
				process_options.on_unusable(error_message, has_drawn)
				local failed_gpu_process = started_gpu_process
				-- If it has drawn models before it failed, it isn't replaced, because a model can be the cause.
				if failed_gpu_process and not has_drawn and not model_gpu_override then failed_gpu_process:select_gpu("software") end
			end, create_command_writer = function(costs)
				local new_command_writer = card_writer.new(memory, costs)
				command_writer = new_command_writer
				return new_command_writer
			end, first_start_delay_ms = process_options.first_start_delay_ms })
		started_gpu_process = own_gpu_process
		own_gpu_process:set_compositor_gpu(options.get_compositor_gpu())
		own_gpu_process:select_gpu(find_model_gpu(window_gpu))
		return own_gpu_process
	end
	local model_gpu_process = { writer = function()
		return get_gpu_process():get_painter() and command_writer or nil
	end, submit_commands = function(pixel_count, callback)
		local shared_memory = pixel_count and options.create_shared_memory(4 * pixel_count)
		local mapped_pixels = shared_memory and shared_memory:map_pixels()
		if pixel_count and not (shared_memory and mapped_pixels) then
			if shared_memory then shared_memory:free() end
			-- The commands are still submitted, because this empties the command writer.
			return get_gpu_process():submit_commands(nil, function() callback(false, nil) end)
		end
		get_gpu_process():submit_commands(shared_memory and shared_memory.fd, function(has_succeeded)
			local pixels = nil --: is(pixels, Optional(memories.UInt32s))
			if has_succeeded and pixel_count and mapped_pixels then
				pixels = memory.UInt32s(pixel_count)
				pixels:copy(0, mapped_pixels, 0, pixel_count)
			end
			if shared_memory then shared_memory:free() end
			callback(has_succeeded, pixels)
		end)
	end, create_image_pool_for_model_frames = function()
		return options.create_image_pool_for_exporter(gpu_process.create_gpu_image_exporter(function() return started_gpu_process end, function()
			local current_command_writer = command_writer
			if not current_command_writer then error("there is no GPU process for models", 0) end
			return current_command_writer:new_id()
		end))
	end }
	--: is(model_gpu_process, card_drawer.Card)
	local model_reader = create_model_reader(reader_options)
	local function read_3d_model(source, callback)
		--: is(source, media_source.MediaSource)
		--: is(callback, create_model_reader.ModelReadCallback)
		--: returns(create_model_reader.Request)
		local opened_source, open_error = media_source(options.model_files, source)
		if opened_source then return model_reader.read(opened_source, callback) end
		local is_cancelled = false
		reader_options.schedule(function()
			if not is_cancelled then callback(nil, "Can't read this model: " .. (open_error or "the file can't be opened") .. ".") end
		end, 0)
		local request = { cancel = function() is_cancelled = true end }
		--: is(request, create_model_reader.Request)
		return request
	end
	return { read_3d_model = read_3d_model, model_gpu_process = model_gpu_process, set_3d_model_limits = function(max_memory_bytes, max_cpu_ms)
		reader_options.most_memory, reader_options.max_cpu_ms = max_memory_bytes, max_cpu_ms
	end, select_gpu = function(gpu)
		if gpu == window_gpu then return end
		window_gpu = gpu
		if started_gpu_process then started_gpu_process:select_gpu(find_model_gpu(gpu)) end
	end }
end

return M
