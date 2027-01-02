-- What the preview of a file depends on besides the file, for pdog.thumbnails: previews are kept under a key that has this in it.
local file_categories = require("files.file_categories")
local model_viewer = require("pdog.viewers.model")
--: local themes = require("pdog.theme")
--: local resources = require("pdog.resource")

local preview_settings_keys = {}

-- get_theme: of the app's look. shows_models: whether previews of 3D models can be made.
function preview_settings_keys.create_preview_settings_key_getter(get_theme, path_from_address, shows_models)
	--: is(get_theme, Function({ Optional(String), Optional(String), Optional(Number) }, { themes.Theme })); is(path_from_address, Function({ String }, { Optional(String) })); is(shows_models, Boolean)
	--: returns(Function({ resources.Resource }, { String }))
	return function(resource)
		--: is(resource, resources.Resource)
		--: returns(String)
		local file_name = resource.name:lower()
		-- The waveform of an audio file without a cover has the theme's color (wave_color in pdog.startup.viewers).
		if file_categories.category_id_from_file_name(file_name) == "audio" then return ("%08x"):format(get_theme(nil, nil, nil).colors.secondary_text_color) end
		if not shows_models or not (file_name:find("%.glb$") or file_name:find("%.gltf$") or file_name:find("%.vrm$")) then return "" end
		local camera_options = model_viewer.camera_options_from_settings(get_theme("model", path_from_address(resource.address) or resource.address, nil).model)
		local light_parameters = {} --: is(light_parameters, List(String))
		for index, light_parameter in ipairs(camera_options.light) do light_parameters[index] = ("%g"):format(light_parameter) end
		return table.concat(light_parameters, " ") .. (" %g %s %g"):format(camera_options.field or 0, camera_options.file_camera and "camera" or "free", camera_options.smooth or 0)
	end
end

return preview_settings_keys
