-- The interface of buffers in the memory of the graphics card that the display server (a Wayland compositor or an X server) can use
-- directly, so that nothing has to be read back.
--: local gpu_process = require("linux.gpu_process")
--: local gpu_image_sharing = require("linux.gpu_image_sharing")
--: local libc = require("c.libc")

local SharedGpuImageBuffers = {} --: is_interface(SharedGpuImageBuffers)
-- The memory layouts that the display server supports, for export_image of linux.gpu_process.
function SharedGpuImageBuffers.list_supported_format_modifiers()
	--: returns(List(gpu_image_sharing.FormatModifier))
end
function SharedGpuImageBuffers.close_image_descriptor(image_descriptor)
	--: is(image_descriptor, libc.Descriptor)
	--: returns()
end
-- Tells the process of the graphics card which card the display server uses, and begins to test whether the server accepts its images. Call
-- this before drawing. Doesn't wait for the result.
function SharedGpuImageBuffers.prepare_image_sharing(window_gpu_process)
	--: is(window_gpu_process, gpu_process.GpuProcess)
	--: returns()
end
-- Returns whether the display server can use images of this size.
function SharedGpuImageBuffers.can_share_images_of_size(window_gpu_process, width_px, height_px)
	--: is(window_gpu_process, gpu_process.GpuProcess); is(width_px, Number); is(height_px, Number)
	--: returns(Boolean)
end
-- Returns the id of a buffer with the image, and closes the image's descriptor. Calls on_released whenever the display server has finished
-- reading the buffer.
function SharedGpuImageBuffers.create_buffer_from_image(exported_image, width_px, height_px, is_translucent, on_released)
	--: is(exported_image, gpu_image_sharing.ExportedImage); is(width_px, Number); is(height_px, Number); is(is_translucent, Boolean)
	--: is(on_released, Function({}, {}))
	--: returns(Number)
end
-- Call this before the connection to the display server is closed.
function SharedGpuImageBuffers.stop_image_sharing()
	--: returns()
end

return { SharedGpuImageBuffers = SharedGpuImageBuffers }
