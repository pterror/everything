-- The interface of what draws the frames of a window or popup. linux.frame_buffer_pool implements it.
local display_lists = require("draw.display_list")
local region = require("draw.region")

-- Called when a frame is finished, immediately or in a later poll. Receives the id of the buffer, such as a wl_buffer or an X11 pixmap, and
-- the parts that differ from the previous frame in device pixels.
--: FrameDrawnCallback = Function({ Number, List(region.PixelBounds) }, {})

-- has_free_buffer(device_width, device_height): Returns whether draw can be called. It needs a buffer of that size that the display server
-- doesn't use.
-- draw(display_list, changed_rects, device_width, device_height, scale, on_drawn): changed_rects is as in window.window's present_frame.
-- enable_deferred_rendering(): From now on, draw leaves out slow CPU work (draw.resampled_image's DeferredRenderTask).
-- run_deferred_work(now_ms): Does some of the work that was left out, for a few ms.
-- has_deferred_work(): Returns whether some of it remains.
-- has_finished_deferred_work(): Returns whether all of it is done and the next draw will show the results.
-- close(): on_drawn isn't called afterward.
--: FrameRenderer = {
--:   has_free_buffer = Method({ Number, Number }, { Boolean }),
--:   draw = Method({ display_lists.DisplayList, List(region.PixelBounds), Number, Number, Number, FrameDrawnCallback }, {}),
--:   enable_deferred_rendering = Method({}, {}), run_deferred_work = Method({ Function({}, { Number }) }, {}),
--:   has_deferred_work = Method({}, { Boolean }), has_finished_deferred_work = Method({}, { Boolean }),
--:   close = Method({}, {}),
--: }

return {}
