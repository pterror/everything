-- Sharing with other devices, off until the person turns it on: the web page, and what each device sees of what is shared.
--
--   sharing({ character_names, log, state, source, home, saving, settings, look, reach, types, disk, trash, models, ways, coloring, schemas, sources, notebook_folders, index_of, container_formats }, file_system, memory_allocator, event_loop, get_current_unix_seconds, generate_random_bytes, create_app_folder, open_image_source, open_video, font_reader, start_page_builder, web_server, list_local_ip_addresses, collect_garbage_for_ms) -> sharing: pdog.sharing. prepare(told): builds the page, told(why): why it can't be built, or nil.
--     serve(now, bases, devices, keep) -> pdog.web_page's Page, or nil and why
--     models, ways, schemas, sources: of the modules here with these names. source: the folder of the program. disk: linux.system's create_disk_folders(). index_of(path): its index, or nil
--     container_formats: the archive formats that a device can open (pdog.local_opener's formats)
local file_systems = require("files.file_system")
local insides = require("files.container_formats")
local path_lookup = require("folders.path_lookup")
local memories = require("bind.memory")
local app_folders = require("files.app_folders")
local browser_origin_ports = require("pdog.browser_origin_ports")
local video_readers = require("video.video_reader")
local font_readers = require("font.font_reader")
local shared_addresses = require("pdog.shared_address_translation")
local streams = require("net.streams")
local abilities = require("computer.platform_interface")
local described = require("web.type_descriptions")
local chosen_document_page_converter = require("pdog.startup.document_page_converter")
local chosen_html_serializer = require("pdog.startup.html_serializer")
local declared_settings = require("pdog.settings_schema")
local document_readers = require("pdog.startup.document_readers")
local sliced_computations = require("pdog.startup.sliced_computations")
local devices_of = require("web.device_registry")
local editing_pictures = require("pdog.image_editing")
local drawing_models = require("pdog.drawing_models")
local files_on_disk = require("folders.disk_folder")
local folders = require("folders.folder")
local looking = require("pdog.open_folder_search")
local looks = require("pdog.appearance")
local making_tiles = require("image.tile_reader")
local jpeg_encoder = require("image.jpeg_encoder")
local pictures = require("image.image_reader")
local png_encoders = require("draw.png_encoder")
local sources = require("video.media_source")
local tiles_of = require("image.tiles")
local names = require("unicode.character_names")
local note_files = require("pdog.note_files")
local open_text = require("pdog.open_text")
local layered_settings = require("pdog.layered_settings")
local own_settings = require("pdog.settings")
local file_search = require("pdog.file_search")
local reaching = require("pdog.resource_client")
local resource_opener = require("pdog.resource_opener")
local results = require("results")
local savings = require("files.save_queue")
local servers = require("web.server")
local serving_fonts = require("pdog.serving_fonts")
local shared_folder = require("pdog.shared_folder")
local shared_notebooks = require("pdog.shared_notebooks")
local sharings = require("pdog.sharing")
local starting_models = require("pdog.startup.models")
local starting_schemas = require("pdog.startup.schemas")
local starting_sources = require("pdog.startup.search_sources")
local starting_ways = require("pdog.startup.viewers")
local thing = require("pdog.resource")
local trashes = require("files.trash")
local web_page = require("pdog.web_page")
local serving_settings_documents = require("pdog.serving_settings_documents")
local settings_documents_codec = require("pdog.settings_documents_for_device_codec")
--: local cascades = require("pdog.settings_cascade")
--: local device_settings_files = require("pdog.startup.device_settings")
local written_of = require("image.encoded_image_cache")
local zip_format = require("files.formats.zip")

--: Options = {
--:   character_names = Function({}, { names.CharacterNames }),
--:   log = Function({ String }, {}),
--:   state = String,
--:   source = String,
--:   home = String,
--:   saving = savings.SaveQueue,
--:   settings = own_settings.Settings,
--:   settings_for_everything = own_settings.Settings,
--:   list_settings_documents_of_computer = Function({}, { List(cascades.SettingsDocument) }),
--:   device_settings = device_settings_files.DeviceSettingsFiles,
--:   look = looks.Looks,
--:   reach = reaching.ResourceClient,
--:   types = described.TypeDescriptions,
--:   disk = files_on_disk.DiskFolders,
--:   trash = trashes.Trash,
--:   models = starting_models.Models,
--:   ways = starting_ways.Ways,
--:   coloring = open_text.Coloring,
--:   schemas = starting_schemas.Schemas,
--:   sources = starting_sources.SearchSources,
--:   notebook_folders = Function({}, { List(note_files.Folder) }),
--:   index_of = Function({ String }, { Optional(file_search.Place) }),
--:   browser_origin_ports = browser_origin_ports.BrowserOriginPorts,
--:   container_formats = List(insides.ContainerFormat),
--: }
--: is_data_type(Options); extends(Options, own_settings.SettingsForEverythingDependency); extends(Options, serving_settings_documents.SettingsDocumentsOfComputerDependency)

-- The folder at a path below another one, looked up each time it's used. Links are followed only within that one (folders.path_lookup), so
-- a path that a device names can't lead out of what is shared with it.
local function create_folder_found_by_relative_path(outermost_folder, path)
	--: is(outermost_folder, folders.Folder); is(path, String)
	--: returns(folders.Folder)
	local names = {} --: is(names, List(String))
	for name in path:gmatch("[^/]+") do names[#names + 1] = name end
	-- use: Called with the folder, or with nil and the failure.
	local function find_folder(use)
		--: is(use, Function({ Optional(folders.Folder), Optional(results.ErrorResult) }, {}))
		--: returns(results.Operation)
		return path_lookup.find_entry_at_path({ outermost_folder }, names, function(found)
			if found.discriminator ~= "done" then return use(nil, found) end
			local chain = found.value and found.value.folder_chain_at_path
			if not chain then return use(nil, results.failed("That folder doesn't exist.")) end
			use(chain[#chain], nil)
		end)
	end
	return { list = function(callback)
		local operation_sequence = results.create_operation_sequence()
		operation_sequence.set_current_operation(find_folder(function(folder, failure)
			if not folder then return callback(failure or results.failed("")) end
			operation_sequence.set_current_operation(folder.list(callback))
		end))
		return operation_sequence.operation
	end, find_entry_by_name = function(name, callback)
		local operation_sequence = results.create_operation_sequence()
		operation_sequence.set_current_operation(find_folder(function(folder, failure)
			if not folder then return callback(failure or results.failed("")) end
			operation_sequence.set_current_operation(folder.find_entry_by_name(name, callback))
		end))
		return operation_sequence.operation
	end }
end

return function(o, file_system, memory_allocator, event_loop, get_current_unix_seconds, generate_random_bytes, create_app_folder, open_image_source, open_video, font_reader, start_page_builder, web_server, list_local_ip_addresses, collect_garbage_for_ms)
	--: is(o, Options)
	--: is(file_system, file_systems.FileSystem); is(memory_allocator, memories.Memory); is(event_loop, results.EventLoop); is(get_current_unix_seconds, Function({}, { Number })); is(generate_random_bytes, Function({ Number }, { String })); is(create_app_folder, Function({ app_folders.AppFolderKind }, { Optional(String), Optional(String) })); is(open_image_source, Function({ sources.MediaSource, pictures.ImageOpenedCallback, Optional(pictures.ImageInfo) }, { pictures.Request })); is(open_video, Function({ sources.MediaSource, video_readers.VideoOpenedCallback }, {})); is(font_reader, font_readers.FontReader); is(start_page_builder, Function({ String }, { Optional(streams.Stream), Optional(String) })); is(web_server, servers.WebServer); is(list_local_ip_addresses, Function({}, { List(String) })); is(collect_garbage_for_ms, Function({ Number }, { Boolean }))
	local log, state, source, home, saving, settings, look = o.log, o.state, o.source, o.home, o.saving, o.settings, o.look
	local reach, types, disk, trash, coloring, notebook_folders = o.reach, o.types, o.disk, o.trash, o.coloring, o.notebook_folders
	local model_opening, model_files, model_limits, loading = o.models.opening, o.models.files, o.models.limits, o.schemas.loading
	local metadata, cropping, pixels_of = o.ways.metadata, o.ways.cropping, o.ways.pixels_of
	local listed_schemas, read_kept_schema, reading_sources, note_sources = o.schemas.list, o.schemas.kept, o.sources.readings, o.sources.notes
	local hash = require("web.hash")
	local tools = event_loop
	local tiles = nil --: is(tiles, Optional(tiles_of.ImageTileReader))
	-- What each device has done, for as long as the program runs.
	local histories, made_pictures, open_models = {}, {}, {}
	--: is(histories, Map(String, shared_folder.History)); is(made_pictures, Map(String, editing_pictures.Made)); is(open_models, Map(String, drawing_models.All))
	local model_writer, font_line = nil, nil --: is(model_writer, Optional(written_of.EncodedImageCache)); is(font_line, Optional(serving_fonts.Line))
	local function open_picture(from, told)
		--: is(from, sources.MediaSource); is(told, pictures.ImageOpenedCallback)
		--: returns(pictures.Request)
		return open_image_source(from, told, nil)
	end
	local function new_written()
		local encode_jpeg, png_encoder = jpeg_encoder.create_jpeg_encoder(memory_allocator), png_encoders(memory_allocator)
		return written_of.create_cache({ event_loop = tools, encode_jpeg = function(image, pause) return encode_jpeg(image, pause) end, encode_png = function(image, pause) return png_encoder.encode_image(image, { pause = pause }) end })
	end
	local function begin_shared(now, gives, device, is_private)
		--: is(now, sharings.Settings); is(gives, String); is(device, String); is(is_private, Boolean)
		--: returns(Optional(web_page.Beginning), Optional(String))
		local history = histories[device] or shared_folder.history()
		histories[device] = history
		local change = nil --: is(change, Optional(shared_folder.Change))
		if sharings.may_change(now, gives, is_private) then
			change = { only_saves = false, trash = trash, at = disk.get_folder, copy = function(entry, place, told) return disk.copy_entry(entry, place, told) end, keep = now.keeps_versions and function(path, content, told)
				trash.add_file_content(path, content, function(new_path, why) told(not new_path and why or nil) end)
			end or nil }
		end
		local made = made_pictures[device] or editing_pictures.create_edited_image_cache()
		made_pictures[device] = made
		local function notebooks_in(outer, label, is_single)
			--: is(outer, String); is(label, String); is(is_single, Boolean)
			--: returns(web_page.Notebooks)
			return function() return shared_notebooks.list_shared_notebooks(notebook_folders(), outer, label, is_single) end
		end
		local function edits_of(shared)
			--: is(shared, shared_folder.Shared)
			local originals = shared.originals
			return originals and editing_pictures.new({ tools = tools, open = open_picture, cropping = cropping, pixels = pixels_of, made = made, originals = originals,
				without = require("image.metadata.remove_metadata").create_metadata_remover({ metadata_reader = metadata, open = open_picture, png_encoder = png_encoders(memory_allocator), image_cropper = cropping }) })
		end
		local function models_of(shared, is_alone)
			--: is(shared, shared_folder.Shared); is(is_alone, Boolean)
			if not model_opening or not model_files then return nil end
			local kept, written = open_models[device] or drawing_models.create_model_cache(), model_writer or new_written()
			open_models[device], model_writer = kept, written
			return drawing_models.new({ tools = tools, memory = memory_allocator, opening = model_opening, on_disk = model_files.on_disk, written = written, path_of = shared.path_of, is_alone = is_alone, kept = kept, most_bytes = function() return model_limits().max_geometry_mebibytes.value * 2 ^ 20 end,
				page_limits = function() return { geometry_bytes = model_limits().max_web_page_geometry_mebibytes.value * 2 ^ 20, texture_bytes = model_limits().max_web_page_texture_memory_mebibytes.value * 2 ^ 20 } end,
				set_of = function(path) return look.get_theme("model", path).model end, opens = require("pdog.viewers.model").camera_options_from_settings })
		end
		local function fonts_of(shared)
			--: is(shared, shared_folder.Shared)
			local line = font_line or serving_fonts.line()
			font_line = line
			return serving_fonts.new({ tools = tools, reader = font_reader, path_of = shared.path_of, names = o.character_names, line = line })
		end
		local function waveforms_of(shared)
			--: is(shared, shared_folder.Shared)
			return require("pdog.serving_waveforms").new({ path_of = shared.path_of, peaks_of = o.ways.peaks_of })
		end
		local function spectrograms_of(shared)
			--: is(shared, shared_folder.Shared)
			return require("pdog.serving_spectrograms").new({ path_of = shared.path_of, open = open_video, tiles = o.ways.spectrograms.tiles, look = o.ways.spectrograms.look, written = new_written(), tools = tools })
		end
		local function documents_of(shared)
			--: is(shared, shared_folder.Shared)
			local document_tools = { now_ms = event_loop.now_ms, schedule = event_loop.schedule, memory = memory_allocator, now_unix_seconds = get_current_unix_seconds } --: is(document_tools, zip_format.ZipFormatDependencies)
			return require("pdog.rendering_texts")({ run_computation_in_slices = sliced_computations.create_run_in_slices(document_tools), document_readers_by_format_id = document_readers.create_document_readers(chosen_html_serializer.create_html_serializer(), document_tools), document_page_converter = chosen_document_page_converter.create_document_page_converter(), tools = document_tools, path_of = shared.path_of, can_change = change ~= nil,
				web = loading and { may = loading.drawn.may, get = loading.get, allow = function(path, done) loading.access.allow(path, "file", "", function(why) done(why) end) end } or nil })
		end
		local function limited(folder, path, only_saves)
			--: is(folder, folders.Folder); is(path, String); is(only_saves, Boolean)
			--: returns(shared_folder.Shared)
			if change then change.only_saves = only_saves end
			return shared_folder.new({ folder = folder, path = path, history = history, tools = tools, change = change })
		end
		local function create_archive_opener_for_shared_folder(shared)
			--: is(shared, shared_folder.Shared)
			--: returns(resource_opener.Opener)
			local opener = require("pdog.local_opener")({ at = function(path) return create_folder_found_by_relative_path(shared.folder, path) end,
				-- Only what is in an archive can be opened: no folder by its path, and no other computer.
				kind = function() return nil end, home = "/", tools = tools, place = function(_, callback)
					--: is(callback, results.ResultCallback(folders.Folder))
					return results.deliver_later(tools, callback, results.failed("Only what is shared can be opened."))
				end, formats = o.container_formats })
			-- What is opened can be copied from, into the shared folder.
			return { open_folder = opener.open_folder, open_place = opener.open_place, open_inside = function(where, told)
				return opener.open_inside(where, function(result)
					if result.discriminator ~= "done" then return told(result) end
					told(results.success(shared.wrap_folder_as_allowed_copy_source(result.value)))
				end)
			end }
		end
		local path = sharings.path_from_share_grant(gives)
		-- folder_path: what is shared, or the folder of a single shared file. file_name: nil: all that is in the folder.
		local function create_settings_access(folder_path, file_name)
			--: is(folder_path, String); is(file_name, Optional(String))
			--: returns(web_page.CreateDeviceSettingsAccess)
			return function(background_picture_name_from_path)
				local address_translation = shared_addresses.create_shared_address_translation({ address_resource_client = reach, shared_folder_path = folder_path, address_of_shared_folder = web_page.SHARED_FOLDER_ADDRESS, only_file_name = file_name })
				return serving_settings_documents.create_device_settings_access({ settings_for_everything = o.settings_for_everything, list_settings_documents_of_computer = o.list_settings_documents_of_computer, settings_of_device = o.device_settings.get_settings_of_device(device),
					can_change_settings_for_everything = sharings.may_change_settings(now, gives, is_private), address_key_from_path = address_translation.find_address_of_path, path_from_address_key = address_translation.find_path_of_address,
					background_picture_name_from_path = background_picture_name_from_path, response_event_loop = event_loop })
			end
		end
		local kind = path and file_system.find_file_type(path)
		local place, name = (path or ""):match("^(.*)/([^/]+)$")
		if path and kind == "dir" then
			local own = limited(disk.get_folder(path), path, false)
			return { folder = own.folder, create_device_settings_access = create_settings_access(path, nil), archive_opener = create_archive_opener_for_shared_folder(own), name = name or "/", notebooks = notebooks_in(path, name or "/", false), can_change = change ~= nil, files = own.files, removed = own.removed, edits = edits_of(own), models = models_of(own, false), fonts = fonts_of(own), waveforms = waveforms_of(own), spectrograms = spectrograms_of(own), documents = documents_of(own) }
		end
		if kind == "file" and name and place then
			if place == "" then place = "/" end
			local own = limited(require("folders.single_entry_folder")(disk.get_folder(place), name), place, true)
			return { folder = own.folder, create_device_settings_access = create_settings_access(place, name), archive_opener = create_archive_opener_for_shared_folder(own), can_change = change ~= nil, edits = edits_of(own), models = models_of(own, true), fonts = fonts_of(own), waveforms = waveforms_of(own), spectrograms = spectrograms_of(own), documents = documents_of(own), name = "Shared", notebooks = notebooks_in(place, "Shared", true), shows = thing.in_folder(reach, "", name) }
		end
		return nil, (name or "The shared item") .. " no longer exists."
	end
	-- By where the sources are, as several versions can be installed.
	local script_path = (create_app_folder("cache") or state) .. "/page-" .. hash.hex_from_bytes(hash.sha256(file_system.realpath(source) or source)):sub(1, 16) .. ".js"
	local function prepare(told)
		--: is(told, Function({ Optional(String) }, {}))
		--: returns()
		local stream, trouble = start_page_builder(script_path)
		if not stream then return told("Can't build the web page: " .. tostring(trouble)) end
		stream:watch(function()
			local text, why = stream:read(65536)
			if text == "" then return end
			stream:close()
			-- After an error, an older page is still there, which might not fit.
			told(text ~= "done" and "Can't build the web page: " .. tostring(text or why) or nil)
		end)
	end
	-- How many free ports to try until one has never served a folder.
	local MAX_FREE_PORT_ATTEMPTS = 20
	-- Search in a shared folder doesn't read metadata, because its results would tell others what is in it, such as prompts.
	local function serve(now, bases, devices, keep)
		--: is(now, sharings.Settings); is(bases, List(String)); is(devices, List(devices_of.Device)); is(keep, Function({ List(devices_of.Device) }, {}))
		local script = file_system.read_file(script_path)
		if not script then return nil, "Can't build the web page." end
		local tiles_now = tiles or making_tiles.create_tile_reader({ event_loop = tools, open_image = open_picture, encoded_image_cache = new_written() })
		tiles = tiles_now
		local connected_devices = devices
		local function keep_devices(new_devices)
			--: is(new_devices, List(devices_of.Device))
			--: returns()
			local is_connected = {} --: is(is_connected, Set(String))
			for _, device in ipairs(new_devices) do is_connected[device.id] = true end
			local removed_device_ids = {} --: is(removed_device_ids, List(String))
			for _, device in ipairs(connected_devices) do if not is_connected[device.id] then removed_device_ids[#removed_device_ids + 1] = device.id end end
			o.device_settings.remove_settings_of_devices(removed_device_ids)
			-- The registry goes on changing its own list.
			connected_devices = {}
			for i, device in ipairs(new_devices) do connected_devices[i] = device end
			keep(new_devices)
		end
		local function serve_page()
			return web_page.serve({ create_device_settings_access_json_codec = settings_documents_codec.DeviceSettingsAccess, create_resource_opener_json_codec = require("pdog.resource_opener_codec").Opener, file_byte_range_codec = require("files.file_codec").Range(require("web.codec").DATA_ONLY_ENDPOINT), file_json_codec = require("files.file_codec").File(require("web.codec").DATA_ONLY_ENDPOINT), web = web_server, port = now.port, places = now.listen, bases = bases, devices = devices, on_device_replaced = o.device_settings.copy_settings_to_device, keep = keep_devices, begin = function(gives, device, is_private) return begin_shared(now, gives, device, is_private) end, search = function(one, shared)
				local others, places = reading_sources(), shared_notebooks.new(tools, reach, one, shared)
				local look = looking.new({ tools = tools, reach = reach, types = types, roots = places.roots, read_properties = nil, index = function(path) return o.index_of(path) end })
				for _, source in ipairs(note_sources({ folders = places.folders, look = look, has_texts = function()
					for _, notebook in ipairs(shared()) do if notebook.path and o.index_of(notebook.path) then return true end end
					return false
				end, path_of = places.path_of, read = places.read, open = function() end })) do others[#others + 1] = source end
				return require("pdog.file_search_provider")(tools, looking.new({ tools = tools, reach = reach, types = types, roots = function() return { one } end, read_properties = nil }), others)
			end, tiles = tiles_now, colors = require("pdog.coloring_texts")(coloring.colorer, assert(coloring.outliner, "sharing needs an outliner"), tools),
				boards = function(side) return require("pdog.reading_boards")({ tools = { now_ms = event_loop.now_ms, schedule = event_loop.schedule, collect_for = collect_garbage_for_ms }, side = side, readers = require("pdog.startup.board_codecs")({ now_ms = event_loop.now_ms, schedule = event_loop.schedule, now_unix_seconds = get_current_unix_seconds, random_bytes = generate_random_bytes }) }) end,
				helping = require("pdog.helping_texts")(require("pdog.device_helpers")(tools, { settings = o.schemas.settings, list = listed_schemas, kept = read_kept_schema }), tools), script = script,
				background = function(path)
					if path:sub(1, 2) == "~/" then path = home .. path:sub(2) end
					local place, name = path:match("^(.*)/([^/]+)$")
					place = place == "" and "/" or place or "/"
					return shared_folder.new({ folder = require("folders.single_entry_folder")(disk.get_folder(place), name or ""), path = place, history = shared_folder.history(), tools = tools, change = nil }).folder
				end })
		end
		local port_error = nil --: is(port_error, Optional(String))
		for _ = 1, now.port == 0 and MAX_FREE_PORT_ATTEMPTS or 1 do
			local page, trouble = serve_page()
			if not page then return nil, trouble end
			port_error = o.browser_origin_ports.claim_port(page.port, "app page")
			if not port_error then return page, nil end
			page:stop()
		end
		return nil, port_error
	end
	local devices_path = state .. "/devices.json"
	local sharing = nil --: is(sharing, Optional(sharings.Sharing))
	-- The window for sharing tells itself where its changes went, as the person looks at that one.
	local settings_changed_by_sharing_window = layered_settings.create_layered_settings({ settings_for_everything = o.settings_for_everything, settings_of_device = o.device_settings.get_settings_of_this_device(), show_changed_layer = function(layer_description) if sharing then sharing.show_changed_layer(layer_description) end end })
	sharing = sharings.new({ settings = settings_changed_by_sharing_window, read_devices = function() return saving.read(devices_path) end, write_devices = function(text)
		saving.replace(devices_path, text, function(ok, trouble)
			if not ok then log("Can't save which devices are connected: " .. (trouble or "unknown")) end
		end)
	end, prepare = prepare, serve = serve, addresses = list_local_ip_addresses, log = log })
	return { sharing = sharing, prepare = prepare, serve = serve }
end
