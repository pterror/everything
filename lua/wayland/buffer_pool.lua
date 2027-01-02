-- Creates the wl_buffers into which linux.frame_buffer_pool draws the frames of a surface.
local connections = require("wayland.connection")
--: local cards = require("linux.gpu_process")
local descriptors = require("linux.descriptors")
--: local shared_gpu_image_buffers = require("linux.shared_gpu_image_buffers")
local frame_buffer_pool = require("linux.frame_buffer_pool")
local frame_renderer = require("wayland.frame_renderer")
local glyph_images = require("text.glyphs")
--: local pixel_row_blenders = require("draw.pixel_row_blender")
local memory = require("bind.memory")
local wire = require("wayland.wire_format")

local u32 = wire.u32

-- card: nil: Only use the CPU.
-- dmabuf: nil: The compositor doesn't support it.
-- is_translucent: Whether the content can have transparent parts.
-- on_release: Called when the compositor releases a buffer.
--: BufferPoolOptions = {
--:   connection = connections.Connection, shm_id = Number, memory = memory.Memory,
--:   create_shared_memory = Function({ Number }, { Optional(descriptors.SharedMemory), Optional(String) }),
--:   glyph_images = glyph_images.GlyphImages, card = Optional(cards.GpuProcess), dmabuf = Optional(shared_gpu_image_buffers.SharedGpuImageBuffers),
--:   is_translucent = Boolean, on_release = Function({}, {}),
--:   pixel_row_blender = pixel_row_blenders.PixelRowBlender,
--: }
--: extends(BufferPoolOptions, pixel_row_blenders.PixelRowBlenderHolder)
--: is_data_type(BufferPoolOptions)

return function(options)
	--: is(options, BufferPoolOptions)
	--: returns(frame_renderer.FrameRenderer)
	local connection = options.connection
	local function create_shared_memory_buffer(shared_memory, width, height, is_translucent, on_release)
		--: is(shared_memory, descriptors.SharedMemory); is(width, Number); is(height, Number); is(is_translucent, Boolean)
		--: is(on_release, Function({}, {}))
		--: returns(Number)
		local pool_id, id = connection:new_id(), connection:new_id()
		connection:set_event_handler(id, function(opcode)
			if opcode == 0 then on_release() end -- release
		end)
		connection:send(options.shm_id, 0, u32(pool_id) .. u32(shared_memory.size), { shared_memory.fd }) -- create_pool
		connection:send(pool_id, 0, u32(id) .. u32(0) .. u32(width) .. u32(height) .. u32(width * 4) .. u32(is_translucent and 0 or 1)) -- create_buffer ARGB8888, XRGB8888
		connection:destroy(pool_id, 1)
		return id
	end
	return frame_buffer_pool.create_frame_renderer({ frame_pixel_memory = options.memory, create_frame_memory = options.create_shared_memory,
		glyph_image_cache = options.glyph_images, window_gpu_process = options.card, gpu_image_buffers = options.dmabuf,
		are_frames_translucent = options.is_translucent,
		pixel_row_blender = options.pixel_row_blender, on_buffer_released = options.on_release,
		create_shared_memory_buffer = create_shared_memory_buffer, on_shared_memory_written = function() end,
		-- The protocol allows destroying a buffer that the compositor still reads, unless its memory is written again.
		destroy_buffer = function(buffer_id) connection:destroy(buffer_id, 0) end })
end
