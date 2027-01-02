-- Serves the program as a web page: the browser runs the same views and only requests the data they need. It's off until the user turns it on.
--
--   web_page.serve({ web, port, places, bases, devices, keep, begin, search, tiles, colors, boards, helping, script, look }) -> web.server's Handing, or nil and why
--     web: linux.system's. port, places, devices, keep: as for web.server. bases: the public addresses, the one for links first
--     begin(gives, device, is_private) -> the Beginning of a device, or nil and why there is none. gives, is_private: what web.device_registry stores for the device. The device can reach everything from there
--     Beginning: { folder, name, notebooks, shows, can_change, files, removed }. notebooks(): those in it, as pdog.shared_notebooks' Shared. can_change: nil: the device can only read. files, removed: as pdog.shared_folder has them. name: the folder's display name. shows: the address below the folder of what is shown first; nil: the folder itself
--     search(root, notebooks): an pdog.search for what is in pdog.open_folder_search's Root. tiles: image.tiles'. colors: pdog.text_colors'. boards(side): pdog.board_views'. helping: pdog.text_helping's. script: page/pdog/start.js with all its imports (lua/annotated_lua/page.lua). look() -> the fields of the user's settings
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
--: Beginning = { folder = folders.Folder, documents = rendered_texts.RenderedTexts, name = String, notebooks = Notebooks, shows = Optional(String), can_change = Optional(Boolean), files = Optional(remote_files.RemoteFiles), removed = Optional(folders.Folder), edits = Optional(picture_edits.PictureEdits), models = Optional(model_views.ModelViews), fonts = Optional(font_views.FontViews), waveforms = Optional(waveforms.Waveforms), spectrograms = Optional(spectrograms.SpectrogramImages), archive_opener = Optional(resource_opener.Opener) }
--: is_data_type(Beginning)
--: local json_codec_types = require("web.json_codec_types")
--: Options = { create_resource_opener_json_codec = Function({ carried.Endpoint }, { carried.JsonCodec(resource_opener.Opener) }), file_byte_range_codec = json_codec_types.FileByteRangeCodec, file_json_codec = json_codec_types.FileJsonCodec, web = servers.WebServer, port = Number, places = List(String), bases = List(String), devices = List(devices_of.Device), keep = Function({ List(devices_of.Device) }, {}), begin = Function({ String, String, Boolean }, { Optional(Beginning), Optional(String) }), search = Function({ looking.Root, Notebooks }, { searches.Search }), tiles = tiles_of.ImageTileReader, colors = text_colors.TextColors, boards = Function({ carried.Endpoint }, { board_views.BoardViews }), helping = text_helping.TextHelping, script = String, look = Function({}, { Map(String, Json) }), background = Function({ String }, { folders.Folder }) }
--: is_data_type(Options)
--: extends(Options, json_codec_types.FileByteRangeCodecNeed)
--: extends(Options, json_codec_types.FileJsonCodecNeed)

local AT, REMOVED = "shared", "removed"

-- The same settings, in which the paths of background pictures are what name_of gives for them.
local function without_paths(value, name_of)
	--: is(value, Json); is(name_of, Function({ String }, { String }))
	--: returns(Json)
	if type(value) ~= "table" or value.discriminator ~= "object" then return value end
	local own = {} --: is(own, Map(String, Json))
	for name, one in pairs(value.fields) do
		local path = name == "background_picture" and type(one) == "table" and one.discriminator == "object" and one.fields.path or nil
		if type(path) == "string" and type(one) == "table" and one.discriminator == "object" then
			local fields = {} --: is(fields, Map(String, Json))
			for key, each in pairs(one.fields) do fields[key] = each end
			fields.path = name_of(path)
			own[name] = { discriminator = "object", fields = fields }
		else own[name] = without_paths(one, name_of) end
	end
	return { discriminator = "object", fields = own }
end

-- Only what a page can use. Not the settings for single things, because these contain paths, also of things that the device can't access.
local function look_for_page(all, name_of)
	--: is(all, Map(String, Json)); is(name_of, Function({ String }, { String }))
	--: returns(String)
	local out = {} --: is(out, Map(String, Json))
	out.color_notation = all.color_notation
	local function only(from, is_kept)
		--: is(from, String); is(is_kept, Function({ String }, { Boolean }))
		--: returns()
		local value, own = all[from], {} --: is(own, Map(String, Json))
		for name, one in pairs(type(value) == "table" and value.discriminator == "object" and value.fields or {}) do if is_kept(name) then own[name] = without_paths(one, name_of) end end
		out[from] = { discriminator = "object", fields = own }
	end
	only("appearance", function(name) return name ~= "by_path" end)
	only("default_view", function() return true end)
	only("sound", function() return true end)
	return json.serialize_surrogateescape({ discriminator = "object", fields = out })
end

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
		local look, at = look_for_page(o.look(), name_of), AT
		if one and one.shows then at = AT .. one.shows end
		local scripts = {} --: is(scripts, List(String))
		if one then scripts[1] = files:get_relative_url("pdog.js") end
		return pages.create_html({ title = "Pandora's Glass", style_sheet = {}, header_elements = {}, main_element = { discriminator = "text", key = "loading", text = one and "Loading…" or trouble or "", live_region_politeness = "status" } }, { language = "en", is_right_to_left = false, max_table_rows = 0,
			style_sheet_urls = { files:get_relative_url("base.css") }, script_urls = scripts, initial_data_json = '{"look":' .. json.serialize_text(look) .. ',"begins":' .. json.serialize_surrogateescape_text(at) .. ',"name":' .. json.serialize_surrogateescape_text(one and one.name or "") .. ',"can_change":' .. (one and one.can_change and "true" or "false") .. ',"can_arrange":' .. (one and one.files and "true" or "false") .. ',"has_models":' .. (one and one.models and "true" or "false") .. "}" })
	end
	handing, why = o.web:host_site({ file_byte_range_codec = o.file_byte_range_codec, file_json_codec = o.file_json_codec, site_name = "pdog", port = o.port, listen_addresses = o.places, saved_devices = o.devices, save_devices = o.keep, get_base_urls = function(port)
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
		look_for_page(o.look(), function(path)
			local name = backgrounds.PREFIX .. name_of(path)
			begins[name] = function(side) return folder_codec.Folder(side).write(o.background(path), name) end
			return name
		end)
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
		return begins
	end, is_device_read_only = function(device)
		local one = begin(device)
		return not one or not one.can_change
	end, create_shared_objects = function() return {} end, page_build_id = "" })
	return handing, why
end

return M
