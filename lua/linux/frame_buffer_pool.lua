-- Draws the frames of a window or popup into buffers that the display server (a Wayland compositor or an X server) shows, on the graphics
-- card if one is available, otherwise on the CPU.
--
-- The CPU draws directly into the buffers, which are in shared memory. The card draws into an image of its own, whose changes are copied to
-- the buffers. These are in shared memory, too, or stay on the card if the display server uses the same one (SharedGpuImageBuffers). Each
-- buffer keeps track of what changed since it was last drawn, and only that is drawn or copied before it's shown.
--: local cards = require("linux.gpu_process")
local descriptors = require("linux.descriptors")
local display_lists = require("draw.display_list")
local frame_renderer = require("wayland.frame_renderer")
--: local shared_gpu_image_buffers = require("linux.shared_gpu_image_buffers")
local glyph_images = require("text.glyphs")
--: local pixel_row_blenders = require("draw.pixel_row_blender")
local gpu_painter = require("draw.gpu_painter")
local memory = require("bind.memory")
local partial_redraw = require("draw.partial_redraw")
local raster = require("draw.raster")
local region = require("draw.region")
local resampled_image = require("draw.resampled_image")

--: local SharedMemory = descriptors.SharedMemory
-- painter: Identifies the card's process that has the image. After a restart of the process, the card has another painter.
--: GpuImage = { canvas_gpu_process = cards.GpuProcess, canvas_painter = gpu_painter.GpuPainter, canvas_image_id = Number, canvas_width_px = Number, canvas_height_px = Number }
-- The image on the card that a buffer shares with the display server.
--: SharedFrameImage = { shared_frame_image_gpu_process = cards.GpuProcess, shared_frame_image_painter = gpu_painter.GpuPainter, shared_frame_image_id = Number }
-- Has either shared_memory and pixels, or gpu_image.
-- id: nil until the card has created the buffer.
-- is_in_use: Whether the display server may still read it.
-- stale_rects: What changed since it was last drawn.
--: SurfaceBuffer = {
--:   frame_buffer_id = Optional(Number), frame_width_px = Number, frame_height_px = Number, frame_shared_memory = Optional(SharedMemory), frame_pixels = Optional(memory.UInt32s),
--:   shared_frame_image = Optional(SharedFrameImage), is_read_by_display_server = Boolean,
--:   stale_rects = List(region.PixelBounds),
--: }
--: local SharedGpuImageBuffers = shared_gpu_image_buffers.SharedGpuImageBuffers
-- window_gpu_process: nil: Only use the CPU.
-- gpu_image_buffers: nil: The display server doesn't support them.
--: FrameRenderingResources = {
--:   frame_pixel_memory = memory.Memory,
--:   create_frame_memory = Function({ Number }, { Optional(SharedMemory), Optional(String) }),
--:   glyph_image_cache = glyph_images.GlyphImages, window_gpu_process = Optional(cards.GpuProcess),
--:   gpu_image_buffers = Optional(SharedGpuImageBuffers),
--:   pixel_row_blender = pixel_row_blenders.PixelRowBlender,
--: }
--: extends(FrameRenderingResources, pixel_row_blenders.PixelRowBlenderHolder)
--: is_data_type(FrameRenderingResources)
-- are_frames_translucent: Whether the content can have transparent parts.
-- on_buffer_released: Called when the display server releases a buffer.
-- create_shared_memory_buffer(shared_memory, device_width, device_height, is_translucent, on_release): Returns the id of a buffer with these
--   pixels. on_release is called whenever the display server has finished reading the buffer.
-- on_shared_memory_written(buffer_id, rects): Called after these parts of a buffer in shared memory have changed.
-- destroy_buffer(buffer_id): May be called while the display server still reads it.
--: FrameBufferPoolOptions = {
--:   frame_pixel_memory = memory.Memory,
--:   create_frame_memory = Function({ Number }, { Optional(SharedMemory), Optional(String) }),
--:   glyph_image_cache = glyph_images.GlyphImages, window_gpu_process = Optional(cards.GpuProcess),
--:   gpu_image_buffers = Optional(SharedGpuImageBuffers), are_frames_translucent = Boolean, on_buffer_released = Function({}, {}),
--:   create_shared_memory_buffer = Function({ SharedMemory, Number, Number, Boolean, Function({}, {}) }, { Number }),
--:   on_shared_memory_written = Function({ Number, List(region.PixelBounds) }, {}), destroy_buffer = Function({ Number }, {}),
--:   pixel_row_blender = pixel_row_blenders.PixelRowBlender,
--: }
--: extends(FrameBufferPoolOptions, FrameRenderingResources)
--: is_data_type(FrameBufferPoolOptions)

local BufferPool = {}
BufferPool.__index = BufferPool

-- One that is shown, one that the display server may still read, and one to write.
local MAX_BUFFERS = 3
local DEFERRED_WORK_SLICE_MS = 4

function BufferPool:has_free_buffer(width, height)
	--: is(width, Number); is(height, Number)
	--: returns(Boolean)
	if #self.buffers < MAX_BUFFERS then return true end
	for _, buffer in ipairs(self.buffers) do
		if not buffer.is_read_by_display_server or buffer.frame_width_px ~= width or buffer.frame_height_px ~= height then return true end
	end
	return false
end

function BufferPool:destroy_buffer(buffer)
	--: is(buffer, SurfaceBuffer)
	--: returns()
	local id, shared_memory, gpu_image = buffer.frame_buffer_id, buffer.frame_shared_memory, buffer.shared_frame_image
	if id then self.options.destroy_buffer(id) end
	if shared_memory then shared_memory:free() end
	if gpu_image then
		if gpu_image.shared_frame_image_gpu_process:get_painter() == gpu_image.shared_frame_image_painter then gpu_image.shared_frame_image_gpu_process:release_image(gpu_image.shared_frame_image_id) end
		gpu_image.shared_frame_image_gpu_process:release_image_id(gpu_image.shared_frame_image_id)
	end
end

-- Adds a buffer on the card. The display server only gets it when it contains the first image.
function BufferPool:add_gpu_buffer(shared_buffers, card, painter, width, height)
	--: is(shared_buffers, SharedGpuImageBuffers); is(card, cards.GpuProcess); is(painter, gpu_painter.GpuPainter); is(width, Number); is(height, Number)
	--: returns(SurfaceBuffer)
	local image_id = card:allocate_image_id()
	local buffer = { frame_buffer_id = nil, frame_width_px = width, frame_height_px = height, frame_shared_memory = nil, frame_pixels = nil,
		shared_frame_image = { shared_frame_image_gpu_process = card, shared_frame_image_painter = painter, shared_frame_image_id = image_id }, is_read_by_display_server = false, stale_rects = { { 0, 0, width, height } } }
	--: is(buffer, SurfaceBuffer)
	card:export_image(image_id, width, height, shared_buffers.list_supported_format_modifiers(), function(export)
		if not export then return end
		-- It may have been destroyed meanwhile.
		local is_in_pool = false
		for _, other in ipairs(self.buffers) do is_in_pool = is_in_pool or other == buffer end
		if not is_in_pool then return shared_buffers.close_image_descriptor(export.fd) end
		buffer.frame_buffer_id = shared_buffers.create_buffer_from_image(export, width, height, self.options.are_frames_translucent, function()
			buffer.is_read_by_display_server = false
			self.options.on_buffer_released()
		end)
	end)
	self.buffers[#self.buffers + 1] = buffer
	return buffer
end

function BufferPool:add_shared_memory_buffer(width, height)
	--: is(width, Number); is(height, Number)
	--: returns(SurfaceBuffer)
	local shared_memory, error_message = self.options.create_frame_memory(width * height * 4)
	if not shared_memory then error(error_message or "", 0) end
	local pixels = shared_memory:map_pixels()
	if not pixels then error("cannot map shared memory", 0) end
	local buffer = { frame_buffer_id = nil, frame_width_px = width, frame_height_px = height, frame_shared_memory = shared_memory, frame_pixels = pixels, shared_frame_image = nil,
		is_read_by_display_server = false, stale_rects = { { 0, 0, width, height } } }
	--: is(buffer, SurfaceBuffer)
	buffer.frame_buffer_id = self.options.create_shared_memory_buffer(shared_memory, width, height, self.options.are_frames_translucent, function()
		buffer.is_read_by_display_server = false
		self.options.on_buffer_released()
	end)
	self.buffers[#self.buffers + 1] = buffer
	return buffer
end

-- Returns a buffer for the next frame, or nil while the display server uses all of them. Destroys buffers that don't fit.
-- painter: The one of the card that the buffer stays on. nil: The buffer is in shared memory.
function BufferPool:take_free_buffer(width, height, painter)
	--: is(width, Number); is(height, Number); is(painter, Optional(gpu_painter.GpuPainter))
	--: returns(Optional(SurfaceBuffer))
	local fitting = {} --: is(fitting, List(SurfaceBuffer))
	for _, buffer in ipairs(self.buffers) do
		local gpu_image = buffer.shared_frame_image
		if buffer.frame_width_px == width and buffer.frame_height_px == height and (gpu_image and gpu_image.shared_frame_image_painter or nil) == painter then
			fitting[#fitting + 1] = buffer
		else
			self:destroy_buffer(buffer)
		end
	end
	self.buffers = fitting
	local best = nil --: is(best, Optional(SurfaceBuffer))
	for _, buffer in ipairs(self.buffers) do
		if not buffer.is_read_by_display_server and (not best or #buffer.stale_rects < #best.stale_rects) then best = buffer end
	end
	if best or #self.buffers == MAX_BUFFERS then return best end
	local card, shared_buffers = self.options.window_gpu_process, self.options.gpu_image_buffers
	if painter and card and shared_buffers then return self:add_gpu_buffer(shared_buffers, card, painter, width, height) end
	return self:add_shared_memory_buffer(width, height)
end

function BufferPool:draw_on_cpu(buffer, display_list, changed_rects, scale)
	--: is(buffer, SurfaceBuffer); is(display_list, display_lists.DisplayList); is(changed_rects, List(region.PixelBounds)); is(scale, Number)
	--: returns()
	local raster_surface, width, height, pixels = self.raster_surface, buffer.frame_width_px, buffer.frame_height_px, buffer.frame_pixels
	if not pixels then error("the processor can't draw into this buffer", 0) end
	if not raster_surface or raster_surface.width ~= width or raster_surface.height ~= height then
		raster_surface = raster.wrap_pixels(self.options.frame_pixel_memory, pixels, width, height, self.options.pixel_row_blender)
		self.raster_surface = raster_surface
	end
	raster_surface.pixels = pixels
	for _, other in ipairs(self.buffers) do region.add_rects(other.stale_rects, changed_rects) end
	if self.is_deferring then self:drop_deferred_tasks_within(buffer.stale_rects, width, height) end
	raster_surface.deferred_render_tasks = self.is_deferring and self.deferred_tasks or nil
	partial_redraw.redraw_rectangles(raster_surface, display_list, buffer.stale_rects, scale, self.options.glyph_image_cache,
		self.options.are_frames_translucent)
	local id, drawn_rects = buffer.frame_buffer_id, buffer.stale_rects
	buffer.stale_rects = {}
	if id then self.options.on_shared_memory_written(id, drawn_rects) end
end

function BufferPool:draw_on_gpu(card, painter, buffer, display_list, changed_rects, scale, on_drawn)
	--: is(card, cards.GpuProcess); is(painter, gpu_painter.GpuPainter); is(buffer, SurfaceBuffer); is(display_list, display_lists.DisplayList)
	--: is(changed_rects, List(region.PixelBounds)); is(scale, Number); is(on_drawn, frame_renderer.FrameDrawnCallback)
	--: returns()
	local width, height, rects, canvas = buffer.frame_width_px, buffer.frame_height_px, changed_rects, self.gpu_canvas
	if not canvas or canvas.canvas_painter ~= painter or canvas.canvas_width_px ~= width or canvas.canvas_height_px ~= height then
		self:release_gpu_canvas()
		canvas = { canvas_gpu_process = card, canvas_painter = painter, canvas_image_id = card:allocate_image_id(), canvas_width_px = width, canvas_height_px = height } --: is(canvas, GpuImage)
		self.gpu_canvas, self.raster_surface, self.deferred_tasks, self.finished_deferred_rects = canvas, nil, {}, {}
		painter:create_image(canvas.canvas_image_id, width, height)
		rects = region.clip_to_size({ { 0, 0, width, height } }, width, height)
	end
	if self.is_deferring then self:drop_deferred_tasks_within(rects, width, height) end
	for _, rect in ipairs(rects) do
		local rect_painter = painter:begin_drawing(canvas.canvas_image_id, width, rect[1], rect[2], rect[3], rect[4],
			self.is_deferring and self.deferred_tasks or nil)
		display_list:draw_with_painter(rect_painter, 0, 0, scale, self.options.glyph_image_cache)
	end
	for _, other in ipairs(self.buffers) do region.add_rects(other.stale_rects, rects) end
	local shared_memory, gpu_image, copied_rects = buffer.frame_shared_memory, buffer.shared_frame_image, buffer.stale_rects
	for _, rect in ipairs(copied_rects) do
		if gpu_image then
			painter:copy_pixels(canvas.canvas_image_id, gpu_image.shared_frame_image_id, rect[1], rect[2], rect[3] - rect[1], rect[4] - rect[2])
		else
			painter:read_pixels(canvas.canvas_image_id, 0, rect[2], width, rect[4] - rect[2], rect[2] * width * 4)
		end
	end
	buffer.stale_rects = {}
	card:submit_commands(shared_memory and shared_memory.fd, function(is_done)
		if self.is_closed then return end
		if not is_done then
			self:release_gpu_canvas()
			local whole = region.clip_to_size({ { 0, 0, width, height } }, width, height)
			if gpu_image then
				-- The buffer was lost with the card. The others are destroyed when the next one is needed.
				local others = {} --: is(others, List(SurfaceBuffer))
				for _, other in ipairs(self.buffers) do
					if other ~= buffer then others[#others + 1] = other end
				end
				self:destroy_buffer(buffer)
				self.buffers = others
				buffer = self:add_shared_memory_buffer(width, height)
				buffer.is_read_by_display_server = true
			end
			region.add_rects(buffer.stale_rects, whole)
			self:draw_on_cpu(buffer, display_list, whole, scale)
			rects = whole
		end
		local id = buffer.frame_buffer_id
		if not id then error("the card made no buffer", 0) end
		if is_done and not gpu_image then self.options.on_shared_memory_written(id, copied_rects) end
		on_drawn(id, rects)
	end)
	-- Submit this separately, so that the card answers the frame and hands it over before it begins with the next video frame.
	if painter:prepare_next_video_frame() then card:submit_commands(nil, function() end) end
end

-- Call this before the parts are drawn again. Drawing them adds the tasks that they still need.
function BufferPool:drop_deferred_tasks_within(rects, width, height)
	--: is(rects, List(region.PixelBounds)); is(width, Number); is(height, Number)
	--: returns()
	local remaining = {} --: is(remaining, List(resampled_image.DeferredRenderTask))
	for _, task in ipairs(self.deferred_tasks) do
		local is_within = false
		for _, rect in ipairs(rects) do
			is_within = is_within or math.max(0, task.x0) >= rect[1] and math.max(0, task.y0) >= rect[2]
				and math.min(width, task.x1) <= rect[3] and math.min(height, task.y1) <= rect[4]
		end
		if not is_within then remaining[#remaining + 1] = task end
	end
	self.deferred_tasks = remaining
end

function BufferPool:enable_deferred_rendering()
	--: returns()
	self.is_deferring = true
end

function BufferPool:has_deferred_work()
	--: returns(Boolean)
	return #self.deferred_tasks > 0
end

function BufferPool:run_deferred_work(now_ms)
	--: is(now_ms, Function({}, { Number }))
	--: returns()
	local end_ms = now_ms() + DEFERRED_WORK_SLICE_MS
	while now_ms() < end_ms do
		local task = table.remove(self.deferred_tasks, 1)
		if not task then return end
		task.run()
		self.finished_deferred_rects[#self.finished_deferred_rects + 1] = { task.x0, task.y0, task.x1, task.y1 }
	end
end

function BufferPool:has_finished_deferred_work()
	--: returns(Boolean)
	return #self.deferred_tasks == 0 and #self.finished_deferred_rects > 0
end

function BufferPool:release_gpu_canvas()
	--: returns()
	local canvas = self.gpu_canvas
	if not canvas then return end
	self.gpu_canvas = nil
	canvas.canvas_painter:release_image(canvas.canvas_image_id)
	canvas.canvas_gpu_process:release_image_id(canvas.canvas_image_id)
end

function BufferPool:draw(display_list, changed_rects, width, height, scale, on_drawn)
	--: is(display_list, display_lists.DisplayList); is(changed_rects, List(region.PixelBounds)); is(width, Number); is(height, Number)
	--: is(scale, Number); is(on_drawn, frame_renderer.FrameDrawnCallback)
	--: returns()
	local card, shared_buffers = self.options.window_gpu_process, self.options.gpu_image_buffers
	if card and shared_buffers then shared_buffers.prepare_image_sharing(card) elseif card then card:set_compositor_gpu(nil, nil) end
	local painter = card and card:get_painter()
	local stays_on_card = card and shared_buffers and painter and shared_buffers.can_share_images_of_size(card, width, height)
	local buffer = self:take_free_buffer(width, height, stays_on_card and painter or nil)
	if not buffer then error("the display server has all buffers", 0) end
	buffer.is_read_by_display_server = true
	local all_rects = {} --: is(all_rects, List(region.PixelBounds))
	for _, rect in ipairs(changed_rects) do all_rects[#all_rects + 1] = rect end
	if #self.deferred_tasks == 0 then
		for _, rect in ipairs(self.finished_deferred_rects) do all_rects[#all_rects + 1] = rect end
		self.finished_deferred_rects = {}
	end
	local rects = region.clip_to_size(all_rects, width, height)
	if card and painter then return self:draw_on_gpu(card, painter, buffer, display_list, rects, scale, on_drawn) end
	self:release_gpu_canvas()
	self:draw_on_cpu(buffer, display_list, rects, scale)
	local id = buffer.frame_buffer_id
	if id then on_drawn(id, rects) end
end

function BufferPool:close()
	--: returns()
	for _, buffer in ipairs(self.buffers) do self:destroy_buffer(buffer) end
	self.buffers, self.is_closed = {}, true
	local canvas = self.gpu_canvas
	self:release_gpu_canvas()
	-- Release it on the card now, instead of when something else is drawn.
	if canvas and canvas.canvas_gpu_process:get_painter() == canvas.canvas_painter then canvas.canvas_gpu_process:submit_commands(nil, function() end) end
end
--: extends(BufferPool, frame_renderer.FrameRenderer)

local M = {}

function M.create_frame_renderer(options)
	--: is(options, FrameBufferPoolOptions)
	--: returns(BufferPool)
	-- gpu_canvas: The image that the card draws into.
	local self = setmetatable({ options = options, buffers = {}, raster_surface = nil, gpu_canvas = nil, is_closed = false, is_deferring = false,
		deferred_tasks = {}, finished_deferred_rects = {} }, BufferPool)
	--: is(self.buffers, List(SurfaceBuffer)); is(self.raster_surface, Optional(raster.Surface)); is(self.gpu_canvas, Optional(GpuImage))
	--: is(self.deferred_tasks, List(resampled_image.DeferredRenderTask)); is(self.finished_deferred_rects, List(region.PixelBounds))
	return self
end

return M
