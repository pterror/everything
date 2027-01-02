-- Opens models for pdog.viewers.model in a window. browser_client.opening_models is the one for a web page, which gets the frames from the computer.
--
--   opening_models({ path_of, opening, files, set_of }) -> an Opener. path_of(at): pdog.disk's. opening: model_3d.open_model's. files: pdog.model_files'
--     A file without a path, such as one in an archive, is read through pdog.resource_client, and what it names from beside it there
local bars = require("ui.bar")
local cameras = require("model_3d.camera")
local elements = require("ui.elements")
local model_opening = require("model_3d.open_model")
local model_files = require("pdog.model_files")
local file_at = require("pdog.resource_file")
local externally_rendered_images = require("draw.externally_rendered_image")
local reaching = require("pdog.resource_client")
local described = require("web.type_descriptions")
local thing = require("pdog.resource")
local model_way = require("pdog.viewers.model")
local declared_settings = require("pdog.settings_schema")
local scenes = require("model_3d.scene")
local shown = require("ui.window_renderer")
local json_codec_types = require("web.json_codec_types")

local floor, max, min = math.floor, math.max, math.min

local LARGEST = 16384
-- A preview is only made of files up to this size (bytes).
local MOST_SMALL = 64 * 1024 * 1024

-- set_of(path): what the settings say of the model at this path ("model"); for one without a path, its address.
--: Options = { path_of = Function({ String }, { Optional(String) }), opening = model_opening.Opening, files = model_files.ModelFiles, set_of = Function({ String }, { declared_settings.Model }) }
--: is_data_type(Options)

local Document = {}
Document.__index = Document
function Document:create_element(key)
	--: is(key, String)
	--: returns(elements.Element)
	return self.make(key)
end
--: extends(Document, shown.DocumentView)

local function lacks_of(all)
	--: is(all, List(scenes.SceneWarning))
	--: returns(List(model_way.ModelWarning))
	local out = {} --: is(out, List(model_way.ModelWarning))
	for i, one in ipairs(all) do out[i] = { text = one.text, is_minor = one.is_minor, is_mark = one.warning_category == "texture size" } end
	return out
end

return function(data_loss_json_codec, file_byte_range_codec, o)
	--: is(data_loss_json_codec, json_codec_types.DataLossJsonCodec)
	--: is(file_byte_range_codec, json_codec_types.FileByteRangeCodec); is(o, Options)
	local function file_of(reach, types, at, part)
		--: is(reach, reaching.ResourceClient); is(types, described.TypeDescriptions); is(at, String); is(part, thing.Resource)
		--: returns(model_opening.File)
		local path = o.path_of(at)
		if path then return o.files.on_disk(path) end
		return o.files.reached(file_at.file_from_resource(data_loss_json_codec, file_byte_range_codec, reach, types, part), function(names, told) file_at.find_file_by_relative_path(data_loss_json_codec, file_byte_range_codec, reach, types, at, names, told) end)
	end
	local opener = { open = function(around, told)
		local path = o.path_of(around.get_address()) or around.get_address()
		o.opening.open(file_of(around.resource_client, around.types, around.get_address(), around.viewed_part), false, function(model, why)
			if not model then return told(nil, why or "Can't read this model.") end
			local timers, is_closed, on_pixels_needed = around.kept:get_timer_queue(), false, {} --: is(on_pixels_needed, List(Function({}, {})))
			local frame_image = externally_rendered_images.create_externally_rendered_image(function()
				timers:schedule_after(0, function()
					for _, callback in ipairs(on_pixels_needed) do callback() end
				end)
			end)
			local function show(done)
				--: is(done, Function({ Optional(model_way.ModelRenderer), Optional(String) }, {}))
				--: returns()
				model.prepare_rendering(function(now, trouble)
					if not now then return done(nil, trouble) end
					local out = { bounds_min = now.bounds_min, bounds_max = now.bounds_max, warnings = lacks_of(now.warnings), subscribe_to_changes = function(callback)
						now.subscribe_to_changes(callback)
						on_pixels_needed[#on_pixels_needed + 1] = callback
					end, load = nil, set_avatar_pose = now.set_shown_avatar_pose, draw = function(projection, w, h, drawn)
						--: is(projection, cameras.Projection); is(w, Number); is(h, Number); is(drawn, Function({ Boolean, Optional(String), Optional(Number) }, {}))
						now.draw(projection, w, h, { needs_pixel_image = frame_image.needs_pixel_image, can_use_shared_gpu_image = true }, function(frame, stops, frame_draw_duration_ms)
							if frame and is_closed then
								if frame.shared_gpu_image then frame.shared_gpu_image:remove_reference() end
							elseif frame then
								frame_image:set_latest_frame(frame)
							end
							drawn(frame ~= nil, stops, frame_draw_duration_ms)
						end)
					end } --: is(out, model_way.ModelRenderer)
					-- Textures that arrive bring what is missing of them.
					now.subscribe_to_changes(function() out.warnings = lacks_of(now.warnings) end)
					done(out, nil)
				end)
			end
			told({ cameras = model.cameras, front = model.scene.front, avatar_scene = model.scene.avatar and model.scene or nil, warnings = lacks_of(model.warnings), create_renderer = show, surface = function(is, wants)
				local wanted_w, wanted_h = 0, 0
				local draw = function(list, w, h, _, status)
					local scale = status.pixels_per_unit or 1
					local device_w, device_h = min(LARGEST, max(1, floor(w * scale + 0.5))), min(LARGEST, max(1, floor(h * scale + 0.5)))
					if device_w ~= wanted_w or device_h ~= wanted_h then
						wanted_w, wanted_h = device_w, device_h
						-- Not while the page is drawn.
						timers:schedule_after(0, function() wants(device_w, device_h) end)
					end
					-- Fills the element: a frame of the wanted size pixel by pixel, one of another size scaled, as while the window is resized, or where the list is drawn at
					-- another scale than the window's.
					if frame_image.latest_frame then
						list:shape({ x = 0, y = 0, width = w, height = h }, { discriminator = "externally_rendered_image", externally_rendered_image = frame_image,
							destination_x = 0, destination_y = 0, destination_width = w, destination_height = h })
					end
				end
				--: is(draw, elements.DrawFunction)
				local document = setmetatable({ scroll_bar_state = bars.new(), has_fixed_size = true, searchable_content = nil, make = function(key)
					frame_image.change_log:record_read("frame")
					-- needs_visible_box: for the scale of the display.
					local one = { discriminator = "drawing", key = key, draw = draw, draw_arguments = { frame_image.change_log.version }, width = 0, height = 0, needs_visible_box = true, control = is() }
					--: is(one, elements.Element)
					return one
				end }, Document)
				--: is(document.make, Function({ String }, { elements.Element }))
				return document
			end, close = function()
				is_closed = true
				frame_image:set_latest_frame(nil)
				model.close()
			end }, nil)
		end)
	end, create_thumbnail = function(side, told, of)
		local path, size = o.path_of(of.at) or of.at, of.viewed_part.value.size_bytes
		if type(size) ~= "number" or size > MOST_SMALL then return told(nil) end
		o.opening.create_thumbnail(file_of(of.reach, of.types, of.at, of.viewed_part), side, false, model_way.camera_options_from_settings(o.set_of(path)), function(image) told(image and { picture = image, is_shaped = true } or nil) end)
	end } --: is(opener, model_way.Opener)
	return opener
end
