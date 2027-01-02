-- The composition root of the web page, as lua/pdog/startup/ is the one of the desktop: it chooses what implements each thing that browser_client.program
-- gets. page/pdog/start.js starts it.
--
--   main(browser, program_parts). program_parts: its create_page_settings, create_settings_viewers, colorer, new_pdf_viewer, font_specimen, window_replacements, find_item_containing_folder, dragged_items and create_archive_viewer are set here;
-- page/pdog/start.js still makes all the others
local browser_types = require("web.browser")
local browser_font_specimen = require("browser_client.browser_font_specimen")
local archive_viewer = require("pdog.viewers.archive")
local disk = require("pdog.disk")
local resource_opener_codec = require("pdog.resource_opener_codec")
local device_settings_access_codec = require("pdog.settings_documents_for_device_codec")
local create_find_item_containing_folder = require("pdog.find_item_containing_folder")
local dragged_items = require("pdog.dragged_items")
local full_bar_value_trackers_by_rounded_maximum = require("pdog.full_bar_value_tracker_by_rounded_maximum")
local program_part_types = require("browser_client.javascript_modules")
local page_settings_module = require("browser_client.browser_appearance")
local settings_viewers = require("pdog.viewers.settings")
local remote_syntax_highlighter = require("browser_client.remote_syntax_highlighter")
local pdf_viewers = require("browser_client.pdf")
local pdf_frames = require("browser_client.pdf_frame")
local resource = require("pdog.resource")
local start_program = require("browser_client.program")
local type_descriptions = require("web.type_descriptions")
local codec = require("web.codec")
local file_codec = require("files.file_codec")
local folder_codec = require("folders.folder_codec")
local property_codec = require("search.property_codec")
local remote_files_codec = require("pdog.remote_files_codec")
--: local json_codec_types = require("web.json_codec_types")
local viewer_types = require("pdog.viewer")
local window_replacements = require("pdog.window_replacements")

return function(browser, program_parts)
	--: is(browser, browser_types.Window); is(program_parts, program_part_types.Parts)
	--: returns()
	program_parts.colorer = remote_syntax_highlighter
	program_parts.font_specimen = browser_font_specimen(browser, program_parts.put_there)
	local new_pdf_frame = pdf_frames(browser, program_parts.put_there)
	program_parts.new_pdf_viewer = function(types)
		--: is(types, type_descriptions.TypeDescriptions)
		--: returns(viewer_types.Viewer)
		return pdf_viewers.new(browser, new_pdf_frame, types)
	end
	program_parts.window_replacements = window_replacements.create_window_replacements()
	-- A page can't look up where a link leads. The computer refuses what would go wrong because of that (pdog.shared_folder).
	local find_item_containing_folder = create_find_item_containing_folder({ get_item_location = resource.strip_version, get_folder_location = resource.strip_version }, function() return nil end)
	program_parts.create_settings_viewers = settings_viewers.create_settings_viewers
	program_parts.create_page_settings = page_settings_module.create_page_settings
	program_parts.find_item_containing_folder = find_item_containing_folder
	program_parts.create_full_bar_value_tracker = full_bar_value_trackers_by_rounded_maximum.create_full_bar_value_tracker
	program_parts.dragged_items = dragged_items.create_dragged_items({ find_item_containing_folder = find_item_containing_folder, item_list_formats = {} })
	local endpoint = codec.DATA_ONLY_ENDPOINT
	local disk_addresses = disk.create_disk_addresses({ folder_to_open_json_codec = resource_opener_codec.Where(endpoint), archive_to_open_json_codec = resource_opener_codec.Inside(endpoint), remote_place_to_open_json_codec = resource_opener_codec.Place(endpoint) })
	program_parts.create_archive_viewer = function(shared_folder_address, folder_viewer)
		--: is(shared_folder_address, String); is(folder_viewer, viewer_types.Viewer)
		--: returns(viewer_types.Viewer)
		return archive_viewer({ find_archive_folder_address_from_file_address = disk.create_shared_folder_archive_address_finder(disk_addresses, shared_folder_address), folder = folder_viewer }).way
	end
	local folder_change_json_codecs = { folder_json_codec = folder_codec.Folder(endpoint), folder_entry_destination_json_codec = folder_codec.EntryDestination(endpoint), new_file_json_codec = folder_codec.NewFile(endpoint),
		new_file_metadata_json_codec = folder_codec.NewFileMetadata(endpoint), new_link_json_codec = folder_codec.NewLink(endpoint), text_property_json_codec = property_codec.TextProperty(endpoint) } --: is(folder_change_json_codecs, json_codec_types.FolderChangeJsonCodecs)
	local remote_files_json_codecs = { move_to_trash_request_json_codec = remote_files_codec.What(endpoint), move_to_trash_result_json_codec = remote_files_codec.Put(endpoint), remote_copy_request_json_codec = remote_files_codec.ToCopy(endpoint),
		remote_copy_result_json_codec = remote_files_codec.Copied(endpoint), data_loss_json_codec = codec.data_loss } --: is(remote_files_json_codecs, json_codec_types.RemoteFilesJsonCodecs)
	local json_codecs = { folder_change_json_codecs = folder_change_json_codecs, remote_files_json_codecs = remote_files_json_codecs, file_byte_range_codec = file_codec.Range(endpoint),
		expected_content_size_json_codec = file_codec.ExpectedContentSize(endpoint), create_device_settings_access_json_codec = device_settings_access_codec.DeviceSettingsAccess } --: is(json_codecs, json_codec_types.PageProgramJsonCodecs)
	start_program(json_codecs, browser, program_parts)
end
