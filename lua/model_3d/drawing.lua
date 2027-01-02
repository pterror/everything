-- What draws a scene (model_3d.scene) as frames, for those who have a scene and those who can draw one: neither knows
-- the other. model_3d.card_drawer is one that draws on the GPU.
--
--   Drawer: show(scene, source, told): told(shown), or told(nil, why) if it can't show this scene. Until then it has
--     taken what it needs from the source and checked it, in pieces that take a few milliseconds each
--   Source: fill(buffer, into, done): copies the bytes of this buffer of the scene, all of them, to `into`; done(why),
--     nil if they are there. picture(image, done): done(the image of the scene decoded, colors not multiplied with
--     alpha), or done(nil)
--   Shown: least, most: the corners of the box around all that it draws. lacks: what of the scene it doesn't show.
--     draw(projection, w, h, outputs, done): done(a frame of w x h device pixels, colors multiplied with alpha, nil, how long drawing it took in ms,
--       or nil if that isn't known or the frame also had to wait for uploads or for images to be created), or done(nil, why);
--       one after the other. outputs: FrameOutputs. changed(hear): hear() whenever the same call would give another frame, as after a
--       texture has arrived. is_whole(): no texture is still on its way. set_avatar_pose(pose). close()
local avatar_motion = require("model_3d.avatar_motion")
local cameras = require("model_3d.camera")
local memories = require("bind.memory")
local externally_rendered_images = require("draw.externally_rendered_image")
local pixel_images = require("draw.pixel_image")
local scenes = require("model_3d.scene")

local M = {}

-- needs_pixel_image: The frame has to have a pixel_image. can_use_shared_gpu_image: It may have a shared_gpu_image. A frame without one
-- always has a pixel_image.
--: FrameOutputs = { needs_pixel_image = Boolean, can_use_shared_gpu_image = Boolean }
--: FrameCallback = Function({ Optional(externally_rendered_images.ExternallyRenderedFrame), Optional(String), Optional(Number) }, {})

local Source = {} --: is_interface(Source)
function Source.fill(buffer_index, destination_bytes, on_buffer_filled)
	--: is(buffer_index, Number)
	--: is(destination_bytes, memories.Bytes)
	--: is(on_buffer_filled, Function({ Optional(String) }, {}))
	--: returns()
end
function Source.picture(image_index, on_image_decoded)
	--: is(image_index, Number)
	--: is(on_image_decoded, Function({ Optional(pixel_images.PixelImage), Optional(Number), Optional(Number) }, {}))
	--: returns()
end
local Shown = {} --: is_interface(Shown)
Shown.bounds_min = {} --: is_interface_field(Shown.bounds_min, List(Number))
Shown.bounds_max = {} --: is_interface_field(Shown.bounds_max, List(Number))
Shown.warnings = {} --: is_interface_field(Shown.warnings, List(scenes.SceneWarning))
function Shown.draw(camera_projection, frame_width_px, frame_height_px, frame_outputs, on_frame_drawn)
	--: is(camera_projection, cameras.Projection)
	--: is(frame_width_px, Number)
	--: is(frame_height_px, Number)
	--: is(frame_outputs, FrameOutputs)
	--: is(on_frame_drawn, FrameCallback)
	--: returns()
end
function Shown.subscribe_to_changes(on_shown_model_changed)
	--: is(on_shown_model_changed, Function({}, {}))
	--: returns()
end
-- Draws the avatar as this pose has moved it from the next frame on. For a scene without an avatar it does nothing.
function Shown.set_shown_avatar_pose(avatar_pose)
	--: is(avatar_pose, avatar_motion.AvatarPose)
	--: returns()
end
function Shown.is_whole()
	--: returns(Boolean)
end
function Shown.close()
	--: returns()
end
local Drawer = {} --: is_interface(Drawer)
function Drawer.show(model_scene, geometry_source, on_model_shown)
	--: is(model_scene, scenes.Scene)
	--: is(geometry_source, Source)
	--: is(on_model_shown, Function({ Optional(Shown), Optional(String) }, {}))
	--: returns()
end

M.Source, M.Shown, M.Drawer = Source, Shown, Drawer

return M
