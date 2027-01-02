-- The applications in this desktop's menu, as far as other parts of the app show what belongs to them: their icons and names, and which processes are theirs. Made once, because the desktop entries
-- are only read once. They are in $XDG_DATA_HOME and $XDG_DATA_DIRS (XDG Base Directory Specification 0.8), which any program of the user can read.
local file_systems = require("files.file_system")
local icon_files = require("applications.icon_files")
local image_readers = require("image.image_reader")
local media_sources = require("video.media_source")
local pixel_images = require("draw.pixel_image")
local process_applications = require("processes.process_application")
local process_application_finders = require("applications.process_application_finder")

-- read_application_icon(desktop_file_id, max_size_px, on_icon_read): on_icon_read gets nil if the application has no icon.
--: DesktopApplications = {
--:   desktop_icon_files = icon_files.Icons,
--:   find_process_application = process_applications.FindProcessApplication,
--:   read_application_icon = Function({ String, Number, Function({ Optional(pixel_images.PixelImage) }, {}) }, {}),
--: }
--: ApplicationIconReaderHolder = { read_application_icon = Function({ String, Number, Function({ Optional(pixel_images.PixelImage) }, {}) }, {}) }
--: is_data_type(ApplicationIconReaderHolder)
--: extends(DesktopApplications, process_applications.ProcessApplicationFinderHolder); extends(DesktopApplications, ApplicationIconReaderHolder)

local M = {}

local function list_data_directory_paths(get_environment_variable)
	--: is(get_environment_variable, Function({ String }, { Optional(String) }))
	--: returns(List(String))
	local home, own, others = get_environment_variable("HOME"), get_environment_variable("XDG_DATA_HOME"), get_environment_variable("XDG_DATA_DIRS")
	if not own or own == "" then own = home and home .. "/.local/share" end
	if not others or others == "" then others = "/usr/local/share:/usr/share" end
	local paths = { own } --: is(paths, List(String))
	for one in others:gmatch("[^:]+") do if one:sub(1, 1) == "/" then paths[#paths + 1] = (one:gsub("(.)/+$", "%1")) end end
	return paths
end

function M.create_desktop_applications(file_system, get_environment_variable, read_image)
	--: is(file_system, file_systems.FileSystem); is(get_environment_variable, Function({ String }, { Optional(String) }))
	--: is(read_image, Function({ media_sources.MediaSource, image_readers.ImageReadOptions, image_readers.ImageReadCallback }, { image_readers.Request }))
	--: returns(DesktopApplications)
	local function list_directory_entry_names(path)
		--: is(path, String)
		--: returns(List(String))
		local names = {} --: is(names, List(String))
		for i, one in ipairs(file_system.list_directory(path) or {}) do names[i] = one.name end
		return names
	end
	local function read_file(path)
		--: is(path, String)
		--: returns(Optional(String))
		return (file_system.read_file(path))
	end
	local data_directory_paths, desktop_entry_directory_paths = list_data_directory_paths(get_environment_variable), {} --: is(desktop_entry_directory_paths, List(String))
	for i, path in ipairs(data_directory_paths) do desktop_entry_directory_paths[i] = path .. "/applications" end
	local desktop_icon_files = icon_files.new({ data_folders = data_directory_paths, list = list_directory_entry_names, read_file = read_file, find_file_type = function(path) return file_system.find_file_type(path) end })
	-- By ID and size, as an application often has many processes.
	local icon_by_request_key, callbacks_by_request_key = {}, {}
	--: is(icon_by_request_key, Map(String, pixel_images.PixelImage)); is(callbacks_by_request_key, Map(String, List(Function({ Optional(pixel_images.PixelImage) }, {}))))
	return { desktop_icon_files = desktop_icon_files,
		find_process_application = process_application_finders.create_process_application_finder({ application_desktop_entry_directory_paths = desktop_entry_directory_paths, list_desktop_entry_directory = list_directory_entry_names, read_desktop_entry_file = read_file }),
		read_application_icon = function(desktop_file_id, max_size_px, on_icon_read)
			local icon_request_key = max_size_px .. " " .. desktop_file_id
			local known_icon, waiting_callbacks = icon_by_request_key[icon_request_key], callbacks_by_request_key[icon_request_key]
			if known_icon then return on_icon_read(known_icon) end
			if waiting_callbacks then
				waiting_callbacks[#waiting_callbacks + 1] = on_icon_read
				return
			end
			local path = desktop_icon_files.find_icon_path({ ids = { desktop_file_id } })
			if not path then return on_icon_read(nil) end
			local callbacks = { on_icon_read } --: is(callbacks, List(Function({ Optional(pixel_images.PixelImage) }, {})))
			callbacks_by_request_key[icon_request_key] = callbacks
			read_image({ path = path }, { max_output_size = { width = max_size_px, height = max_size_px } }, function(image)
				icon_by_request_key[icon_request_key], callbacks_by_request_key[icon_request_key] = image, nil
				for _, callback in ipairs(callbacks) do callback(image) end
			end)
		end }
end

return M
