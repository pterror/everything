-- How frames of 3D models get to the window: the size and antialiasing that the viewer asks for, and the images that the GPU process for models
-- shares with the one that draws windows, both with pretended processes.
local affines = require("draw.affine")
local externally_rendered_images = require("draw.externally_rendered_image")
local gpu_processes = require("linux.gpu_process")
local image_pools = require("linux.shared_gpu_image_pool")
local model_viewers = require("pdog.viewers.model")
local protocol = require("library_process.protocol")
local shapes = require("draw.shape")
local support = ...

local eq = support.eq
local nothing = function() end

local T = {}

-- A GPU process that is ready on a graphics card with this device number. answer(word, id, fields, descriptors): as if the process had sent it.
-- sent_messages: what the app has sent to it.
local function create_pretended_gpu_process(device_number)
	local received, sent_messages, decode, closed_descriptors = {}, {}, protocol.reader(), {}
	local gpu_process = gpu_processes.create_gpu_process({
		-- There is no process to end, and the ID 0 would mean the process group of the tests.
		c = setmetatable({ close = function(descriptor) closed_descriptors[#closed_descriptors + 1] = descriptor end, kill = nothing, waitpid = function(process_id) return process_id, 0 end }, { __index = support.libc }),
		memory = support.memory, architecture = "x86_64", root = support.root, now_ms = support.now_ms, log = nothing, files = support.files,
		pixel_row_blender = support.pixel_row_blender, getenv = nothing, get_shader_cache_path = nothing, on_unusable = nothing,
		socket_event_loop = { watch_descriptor = nothing, schedule = nothing },
	})
	local function answer(word, id, fields, descriptors)
		received[#received + 1] = { received_descriptors = descriptors or {},
			data = protocol.write({ word = word, id = id, name = "", values = { { discriminator = "fields", fields = fields or {} } } }) }
		gpu_process:receive()
	end
	local function start()
		gpu_process.connection = { close = nothing, receive = function() return table.remove(received, 1) end, send = function(_, data)
			for _, message in ipairs(decode(data)) do sent_messages[#sent_messages + 1] = message end
		end }
		local node = { discriminator = "items", items = { 226, device_number } }
		answer("ready", 0, { shares = true, nodes = { discriminator = "items", items = { node } }, importable_format_modifiers = { discriminator = "items", items = { 1, 2 } } })
	end
	start()
	return { gpu_process = gpu_process, answer = answer, sent_messages = sent_messages, closed_descriptors = closed_descriptors, start = start }
end

local function create_pool(model_process, window_process)
	local last_image_id = 0
	local exporter = gpu_processes.create_gpu_image_exporter(function() return model_process.gpu_process end, function()
		last_image_id = last_image_id + 1
		return last_image_id
	end)
	return image_pools.create_shared_gpu_image_pool(exporter, gpu_processes.create_gpu_image_importer(function() return window_process.gpu_process end))
end

local EXPORTED_IMAGE_FIELDS = { offset = 0, pitch = 1280, high = 1, low = 2, most_w = 16384, most_h = 16384 }

-- Answers what the processes were asked after the message with this index. Returns how many images were exported.
local function answer_image_requests(model_process, window_process, first_model_message, first_window_message)
	local exported_image_count = 0
	for index = first_model_message, #model_process.sent_messages do
		local message = model_process.sent_messages[index]
		if message.word == "export" then
			exported_image_count = exported_image_count + 1
			model_process.answer("exported", message.id, EXPORTED_IMAGE_FIELDS, { 100 + message.id })
		end
	end
	for index = first_window_message, #window_process.sent_messages do
		local message = window_process.sent_messages[index]
		if message.word == "import" then window_process.answer("imported", message.id) end
	end
	return exported_image_count
end

-- Returns a pool whose images both processes have.
local function create_ready_pool(model_process, window_process)
	local pool = create_pool(model_process, window_process)
	eq(pool.take_unused_image(320, 200), nil, "not for a size that may only last for one frame")
	eq(pool.take_unused_image(320, 200), nil, "the frame doesn't wait for the image")
	eq(answer_image_requests(model_process, window_process, 1, 1), 3)
	return pool
end

function T.shared_images_are_only_written_while_nothing_uses_them()
	local model_process, window_process = create_pretended_gpu_process(128), create_pretended_gpu_process(128)
	local pool = create_ready_pool(model_process, window_process)
	eq(window_process.sent_messages[1].values[1].fields.pitch, 1280)
	eq(table.concat(window_process.closed_descriptors, " "), "101 102 103")
	local first, second, third = pool.take_unused_image(320, 200), pool.take_unused_image(320, 200), pool.take_unused_image(320, 200)
	eq(first ~= second and second ~= third and first ~= third, true)
	eq(pool.take_unused_image(320, 200), nil)
	second:remove_reference()
	eq(pool.take_unused_image(320, 200), second)
end

function T.an_image_is_in_use_until_the_window_process_has_run_the_commands_that_read_it()
	local model_process, window_process = create_pretended_gpu_process(128), create_pretended_gpu_process(128)
	local shared_image = create_ready_pool(model_process, window_process).take_unused_image(320, 200)
	local rendered_image = externally_rendered_images.create_externally_rendered_image(nothing)
	rendered_image:set_latest_frame({ shared_gpu_image = shared_image })
	local painter = window_process.gpu_process.painter
	painter:create_image(4000, 320, 200)
	local target = painter:begin_drawing(4000, 320, 0, 0, 320, 200)
	shapes.draw_shape(target, { x = 0, y = 0, width = 320, height = 200 },
		{ discriminator = "externally_rendered_image", externally_rendered_image = rendered_image,
			destination_x = 0, destination_y = 0, destination_width = 320, destination_height = 200 },
		{ to_device = affines.multiply({ a = 1, b = 0, c = 0, d = 1, e = 0, f = 0 }, { a = 1, b = 0, c = 0, d = 1, e = 0, f = 0 }) })
	window_process.gpu_process:submit_commands(nil, nothing)
	eq(rendered_image.needs_pixel_image, true, "the first frame has to have pixels, but painting on the graphics card asks for none")
	rendered_image:set_latest_frame({ pixel_image = { pixels = support.memory.UInt32s(320 * 200), width = 320, height = 200 } })
	eq(shared_image.reference_count, 1)
	window_process.answer("done", 1)
	eq(shared_image.reference_count, 0)
end

function T.images_arent_shared_between_different_graphics_cards()
	local model_process, window_process = create_pretended_gpu_process(128), create_pretended_gpu_process(129)
	local pool = create_pool(model_process, window_process)
	for _ = 1, 3 do eq(pool.take_unused_image(320, 200), nil) end
	eq(#model_process.sent_messages, 0)
end

function T.images_that_cant_be_shared_are_not_requested_again()
	local model_process, window_process = create_pretended_gpu_process(128), create_pretended_gpu_process(128)
	local pool = create_pool(model_process, window_process)
	for _ = 1, 2 do pool.take_unused_image(320, 200) end
	for image_id = 1, 3 do model_process.answer("not exported", image_id) end
	local message_count = #model_process.sent_messages
	eq(pool.take_unused_image(320, 200), nil)
	eq(#model_process.sent_messages, message_count)
	eq(model_process.gpu_process.painter ~= nil, true, "the process goes on")
end

function T.images_are_created_again_after_the_window_process_has_ended()
	local model_process, window_process = create_pretended_gpu_process(128), create_pretended_gpu_process(128)
	local pool = create_ready_pool(model_process, window_process)
	local displayed_image = pool.take_unused_image(320, 200)
	window_process.gpu_process:end_process("", "none")
	eq(pool.take_unused_image(320, 200), nil)
	local model_messages, window_messages = #model_process.sent_messages + 1, #window_process.sent_messages + 1
	window_process.start()
	pool.take_unused_image(320, 200)
	eq(answer_image_requests(model_process, window_process, model_messages, window_messages), 3)
	local new_image = pool.take_unused_image(320, 200)
	eq(new_image ~= nil and new_image ~= displayed_image, true)
	displayed_image:remove_reference()
	eq(model_process.sent_messages[#model_process.sent_messages].word, "gone")
end

function T.a_painter_without_the_graphics_card_gets_earlier_pixels_and_requests_new_ones()
	local request_count = 0
	local rendered_image = externally_rendered_images.create_externally_rendered_image(function() request_count = request_count + 1 end)
	eq(rendered_image:find_pixel_image(), nil)
	local first_pixels, second_pixels = { width = 1, height = 1 }, { width = 1, height = 1 }
	rendered_image:set_latest_frame({ pixel_image = first_pixels })
	eq(rendered_image:find_pixel_image(), first_pixels)
	eq(request_count, 0)
	rendered_image:set_latest_frame({ shared_gpu_image = { remove_reference = nothing } })
	eq(rendered_image:find_pixel_image(), first_pixels)
	eq(rendered_image:find_pixel_image(), first_pixels)
	eq(request_count, 1, "once for a frame")
	eq(rendered_image.needs_pixel_image, true)
	rendered_image:set_latest_frame({ pixel_image = second_pixels })
	eq(rendered_image:find_pixel_image(), second_pixels)
end

-- A model in the viewer, with an element of 800 x 600 device pixels. frames: each { width, height, samples_per_axis, finish }, where finish(frame_draw_duration_ms) is for the
-- renderer. drag(x): moves the pointer to x while the button is held. rest(): the time without a move after which a movement has ended.
local function open_viewed_model()
	local frames, scheduled, control_properties, resize = {}, {}, nil, nil
	local function setting(value) return { value = value } end
	local model_settings = { directional_light_azimuth_degrees = setting(0), directional_light_elevation_degrees = setting(45), ambient_light_intensity = setting(1), directional_light_intensity = setting(1),
		camera_vertical_field_of_view_degrees = setting(40), open_at_first_file_camera = setting(false), supersampling_per_axis = setting(2) }
	local renderer = { bounds_min = { -1, -1, -1 }, bounds_max = { 1, 1, 1 }, warnings = {}, subscribe_to_changes = nothing, draw = function(projection, width, height, on_frame_drawn)
		frames[#frames + 1] = { width = width, height = height, samples_per_axis = projection.smooth, finish = function(frame_draw_duration_ms) on_frame_drawn(true, nil, frame_draw_duration_ms) end }
	end }
	local opened_model = { cameras = {}, front = 0, warnings = {}, create_renderer = function(on_renderer_created) on_renderer_created(renderer) end, surface = function(get_control_properties, on_surface_resized)
		control_properties, resize = get_control_properties(), on_surface_resized
		return {}
	end, close = nothing }
	local timer_queue = { schedule_after = function(_, _, callback)
		scheduled[callback] = true
		return callback
	end, cancel_timer = function(_, callback) scheduled[callback] = nil end }
	model_viewers.new({ now_ms = support.now_ms, opener = { open = function(_, on_model_opened) on_model_opened(opened_model) end } }).open({
		resource = { name = "ring.glb" }, kept = { get_timer_queue = function() return timer_queue end }, get_theme = function() return { model = model_settings } end, on_state_changed = nothing, label = nothing,
		drag_of = function() return "turn view" end,
	}, nothing)
	resize(800, 600)
	local function point(discriminator, x)
		control_properties.on_pointer_input({ discriminator = discriminator, x = x, y = 300, button = "left", element_width = 800, element_height = 600 })
	end
	point("press", 0)
	return { frames = frames, drag = function(x) point("move", x) end, rest = function()
		local callbacks = scheduled
		scheduled = {}
		for callback in pairs(callbacks) do callback() end
	end }
end

local function check_latest_frame(viewed_model, samples_per_axis)
	local frame = viewed_model.frames[#viewed_model.frames]
	eq(frame.width .. "x" .. frame.height, "800x600")
	eq(frame.samples_per_axis, samples_per_axis)
	return frame
end

function T.a_model_that_moves_keeps_all_pixels_and_gets_its_antialiasing_back()
	local viewed_model = open_viewed_model()
	-- Of the first frame it isn't known how long only drawing took.
	check_latest_frame(viewed_model, 2).finish(nil)
	viewed_model.drag(5)
	check_latest_frame(viewed_model, 2).finish(900)
	viewed_model.drag(10)
	check_latest_frame(viewed_model, 1).finish(5)
	viewed_model.drag(20)
	check_latest_frame(viewed_model, 2).finish(12)
	viewed_model.drag(30)
	check_latest_frame(viewed_model, 2)
end

function T.a_model_that_is_slow_to_draw_is_antialiased_when_it_rests()
	local viewed_model = open_viewed_model()
	check_latest_frame(viewed_model, 2).finish(400)
	for x = 10, 50, 10 do
		viewed_model.drag(x)
		check_latest_frame(viewed_model, 1).finish(100)
	end
	viewed_model.rest()
	check_latest_frame(viewed_model, 2)
end

function T.only_the_latest_view_is_drawn_after_the_frame_that_is_being_drawn()
	local viewed_model = open_viewed_model()
	viewed_model.frames[1].finish(5)
	for x = 10, 50, 10 do viewed_model.drag(x) end
	eq(#viewed_model.frames, 2)
	viewed_model.frames[2].finish(5)
	eq(#viewed_model.frames, 3)
	viewed_model.frames[3].finish(5)
	eq(#viewed_model.frames, 3)
end

return T
