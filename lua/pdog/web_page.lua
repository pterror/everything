-- Serves the program as a web page: the browser runs the same views and only requests the data they need. It's off until the user turns it on.
--
--   web_page.serve({ web, port, places, bases, devices, keep, begin, search, tiles, colors, boards, helping, script }) -> web.server's Handing, or nil and why
--     web: linux.system's. port, places, devices, keep: as for web.server. bases: the public addresses, the one for links first
--     begin(gives, device, is_private) -> the Beginning of a device, or nil and why there is none. gives, is_private: what web.device_registry stores for the device. The device can reach everything from there
--     Beginning: { folder, name, notebooks, shows, can_change, files, removed }. notebooks(): those in it, as pdog.shared_notebooks' Shared. can_change: nil: the device can only read. files, removed: as pdog.shared_folder has them. create_device_settings_access: of pdog.serving_settings_documents, for this device. name: the folder's display name. shows: the address below the folder of what is shown first; nil: the folder itself
--     search(root, notebooks): an pdog.search for what is in pdog.open_folder_search's Root. tiles: image.tiles'. colors: pdog.text_colors'. boards(side): pdog.board_views'. helping: pdog.text_helping's. script: page/pdog/start.js with all its imports (lua/annotated_lua/page.lua).
--     background(path) -> a folder.Folder with only the picture there, which only reads. It's asked for the settings' background pictures; the device isn't told their paths, but names that are made up here
local backgrounds = require("pdog.backgrounds")
local carried = require("web.codec")
local devices_of = require("web.device_registry")
local files_of = require("web.page_files")
local folder_codec = require("folders.folder_codec")
local folders = require("folders.folder")
local json = require("web.json")
local looking = require("pdog.open_folder_search")
local nine_patch = require("image.nine_patch")
local pages = require("ui.page")
local reaching = require("web.resource_server")
local search_codec = require("pdog.search_codec")
local font_views = require("pdog.font_views")
local font_views_codec = require("pdog.font_views_codec")
local spectrograms = require("audio_analysis.spectrogram_images")
local spectrograms_codec = require("audio_analysis.spectrogram_images_codec")
local waveforms = require("audio_analysis.waveforms")
local waveforms_codec = require("audio_analysis.waveforms_codec")
local model_views = require("pdog.model_views")
local model_views_codec = require("pdog.model_views_codec")
local picture_edits = require("pdog.remote_image_edits")
local remote_image_edits_codec = require("pdog.remote_image_edits_codec")
local remote_files = require("pdog.remote_files")
local remote_files_codec = require("pdog.remote_files_codec")
local searches = require("pdog.search")
local servers = require("web.server")
--: local settings_documents_for_device = require("pdog.settings_documents_for_device")
local shared_notebooks = require("pdog.shared_notebooks")
local rendered_texts = require("pdog.rendered_texts")
local rendered_texts_codec = require("pdog.rendered_texts_codec")
local board_views = require("pdog.board_views")
local board_views_codec = require("pdog.board_views_codec")
local text_colors = require("pdog.text_colors")
local text_colors_codec = require("pdog.text_colors_codec")
local resource_opener = require("pdog.resource_opener")
local text_helping = require("pdog.text_helping")
local text_helping_codec = require("pdog.text_helping_codec")
local tiles_codec = require("image.tiles_codec")
local tiles_of = require("image.tiles")

local M = {}

--: local Json = json.Json
--: Notebooks = Function({}, { List(shared_notebooks.Shared) })
-- Gets background_picture_name_from_path, and returns what pdog.serving_settings_documents.create_device_settings_access does.
--: CreateDeviceSettingsAccess = Function({ Function({ String }, { String }) }, { settings_documents_for_device.DeviceSettingsAccess, Function({}, { settings_documents_for_device.SettingsDocumentsForDevice }), Function({}, { Map(String, String) }) })
--: Beginning = { create_device_settings_access = CreateDeviceSettingsAccess, folder = folders.Folder, documents = rendered_texts.RenderedTexts, name = String, notebooks = Notebooks, shows = Optional(String), can_change = Optional(Boolean), files = Optional(remote_files.RemoteFiles), removed = Optional(folders.Folder), edits = Optional(picture_edits.PictureEdits), models = Optional(model_views.ModelViews), fonts = Optional(font_views.FontViews), waveforms = Optional(waveforms.Waveforms), spectrograms = Optional(spectrograms.SpectrogramImages), archive_opener = Optional(resource_opener.Opener) }
--: is_data_type(Beginning)
--: local json_codec_types = require("web.json_codec_types")
--: Options = { create_device_settings_access_json_codec = Function({ carried.Endpoint }, { carried.JsonCodec(settings_documents_for_device.DeviceSettingsAccess) }), create_resource_opener_json_codec = Function({ carried.Endpoint }, { carried.JsonCodec(resource_opener.Opener) }), file_byte_range_codec = json_codec_types.FileByteRangeCodec, file_json_codec = json_codec_types.FileJsonCodec, web = servers.WebServer, port = Number, places = List(String), bases = List(String), devices = List(devices_of.Device), keep = Function({ List(devices_of.Device) }, {}), on_device_replaced = Optional(Function({ String, String }, {})), begin = Function({ String, String, Boolean }, { Optional(Beginning), Optional(String) }), search = Function({ looking.Root, Notebooks }, { searches.Search }), tiles = tiles_of.ImageTileReader, colors = text_colors.TextColors, boards = Function({ carried.Endpoint }, { board_views.BoardViews }), helping = text_helping.TextHelping, script = String, background = Function({ String }, { folders.Folder }) }
--: is_data_type(Options)
--: extends(Options, json_codec_types.FileByteRangeCodecNeed)
--: extends(Options, json_codec_types.FileJsonCodecNeed)
--: extends(Options, json_codec_types.CreateDeviceSettingsAccessJsonCodecDependency)
--: extends(Options, servers.DeviceReplacementListener)

local AT, REMOVED = "shared", "removed"
M.SHARED_FOLDER_ADDRESS = AT

function M.serve(o)
	--: is(o, Options)
	--: returns(Optional(servers.HostedSite), Optional(String))
	local files = files_of.new({ ["base.css"] = pages.BASE_CSS, ["pdog.js"] = o.script })
	local names, count = {}, 0 --: is(names, Map(String, String))
	local function name_of(path)
		--: is(path, String)
		--: returns(String)
		local name = names[path]
		if not name then
			count = count + 1
			name = ("%d%s"):format(count, nine_patch.is_nine_patch_file_name(path) and ".9.png" or "")
			names[path] = name
		end
		return name
	end
	local handing, why = nil, nil
	--: is(handing, Optional(servers.HostedSite)); is(why, Optional(String))
	local function begin(device)
		--: is(device, String)
		--: returns(Optional(Beginning), Optional(String))
		local gives = handing and handing.device_registry:find_granted_access(device)
		if not gives then return nil, "Nothing is shared with this device." end
		return o.begin(gives, device, handing and handing.device_registry:is_connection_private(device) or false)
	end
	local function page(device)
		--: is(device, String)
		--: returns(String)
		local one, trouble = begin(device)
		local at, settings_documents_json = AT, {} --: is(settings_documents_json, List(Json))
		if one and one.shows then at = AT .. one.shows end
		if one then
			local _, describe_settings_documents = one.create_device_settings_access(name_of)
			for i, document in ipairs(describe_settings_documents().settings_documents) do
				local fields = { settings_document_id = document.settings_document_id, fields_json = document.fields_json, can_device_change = document.can_device_change } --: is(fields, Map(String, Json))
				settings_documents_json[i] = { discriminator = "object", fields = fields }
			end
		end
		local scripts = {} --: is(scripts, List(String))
		if one then scripts[1] = files:get_relative_url("pdog.js") end
		return pages.create_html({ title = "Pandora's Glass", style_sheet = {}, header_elements = {}, main_element = { discriminator = "text", key = "loading", text = one and "Loading…" or trouble or "", live_region_politeness = "status" } }, { language = "en", is_right_to_left = false, max_table_rows = 0,
			style_sheet_urls = { files:get_relative_url("base.css") }, script_urls = scripts, initial_data_json = '{"settings_documents":' .. json.serialize_surrogateescape({ discriminator = "list", items = settings_documents_json }) .. ',"begins":' .. json.serialize_surrogateescape_text(at) .. ',"name":' .. json.serialize_surrogateescape_text(one and one.name or "") .. ',"can_change":' .. (one and one.can_change and "true" or "false") .. ',"can_arrange":' .. (one and one.files and "true" or "false") .. ',"has_models":' .. (one and one.models and "true" or "false") .. "}" })
	end
	handing, why = o.web:host_site({ file_byte_range_codec = o.file_byte_range_codec, file_json_codec = o.file_json_codec, site_name = "pdog", port = o.port, listen_addresses = o.places, saved_devices = o.devices, save_devices = o.keep, on_device_replaced = o.on_device_replaced, get_base_urls = function(port)
		local all = {} --: is(all, List(String))
		for i, one in ipairs(o.bases) do all[i] = one end
		all[#all + 1] = ("http://localhost:%d"):format(port)
		all[#all + 1] = ("http://127.0.0.1:%d"):format(port)
		return all
	end, get_content = function(path, device)
		if path == "/" then return { media_type = "text/html; charset=utf-8", body = page(device) } end
		return files:find_content(path)
	end, get_root_writers = function(device)
		local one = begin(device)
		if not one then return nil end
		local search = o.search({ at = AT, name = one.name, folder = one.folder }, one.notebooks)
		local begins = { search = function(side) return search_codec.Search(side).write(search, "search") end, [AT] = function(side) return folder_codec.Folder(side).write(one.folder, AT) end, tiles = function(side) return tiles_codec.ImageTileReader(side).write(o.tiles, "tiles") end, colors = function(side) return text_colors_codec.TextColors(side).write(o.colors, "colors") end, boards = function(side) return board_views_codec.BoardViews(side).write(o.boards(side), "boards") end, documents = function(side) return rendered_texts_codec.RenderedTexts(side).write(one.documents, "documents") end, helping = function(side) return text_helping_codec.TextHelping(side).write(o.helping, "helping") end } --: is(begins, reaching.RootWriters)
		local own_files, removed, edits = one.files, one.removed, one.edits
		if edits then begins.edits = function(side) return remote_image_edits_codec.PictureEdits(side).write(edits, "edits") end end
		local device_settings_access, _, list_background_picture_paths = one.create_device_settings_access(name_of)
		local function offer_background_pictures()
			--: returns()
			for picture_name, path in pairs(list_background_picture_paths()) do
				local name = backgrounds.PREFIX .. picture_name
				begins[name] = begins[name] or function(side) return folder_codec.Folder(side).write(o.background(path), name) end
			end
		end
		offer_background_pictures()
		local archive_opener = one.archive_opener
		if archive_opener then begins.open = function(side) return o.create_resource_opener_json_codec(side).write(archive_opener, "open") end end
		local models = one.models
		if models then begins.models = function(side) return model_views_codec.ModelViews(side).write(models, "models") end end
		local fonts = one.fonts
		if fonts then begins.fonts = function(side) return font_views_codec.FontViews(side).write(fonts, "fonts") end end
		local measured = one.waveforms
		if measured then begins.waveforms = function(side) return waveforms_codec.Waveforms(side).write(measured, "waveforms") end end
		local pictured = one.spectrograms
		if pictured then begins.spectrograms = function(side) return spectrograms_codec.SpectrogramImages(side).write(pictured, "spectrograms") end end
		if own_files and removed then
			begins.files = function(side) return remote_files_codec.RemoteFiles(side).write(own_files, "files") end
			begins[REMOVED] = function(side) return folder_codec.Folder(side).write(removed, REMOVED) end
		end
		-- A device that can't change files still has settings of its own.
		if not one.can_change then
			for name, write_object in pairs(begins) do begins[name] = function(side) return write_object(carried.create_read_only_endpoint(side)) end end
		end
		begins.settings = function(side)
			return o.create_device_settings_access_json_codec(side).write({ read_settings_documents = function(callback)
				-- A picture that the settings name since the page was opened.
				offer_background_pictures()
				return device_settings_access.read_settings_documents(callback)
			end, subscribe_to_settings_changes = device_settings_access.subscribe_to_settings_changes, change_settings_from_device = device_settings_access.change_settings_from_device }, "settings")
		end
		return begins
	end, is_device_read_only = function(device) return begin(device) == nil end, create_shared_objects = function() return {} end, page_build_id = "" })
	return handing, why
end

return M
