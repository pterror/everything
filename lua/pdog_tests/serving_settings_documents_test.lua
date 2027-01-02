-- The settings that a browser gets, and those it can change (pdog.serving_settings_documents, pdog.shared_address_translation).
local json = require("web.json")
local program_settings = require("pdog.settings")
local resource_client = require("web.resource_addresses")
local resources = require("pdog.resource")
local serving_settings_documents = require("pdog.serving_settings_documents")
local shared_address_translation = require("pdog.shared_address_translation")
local support = ...
local eq = support.eq
local T = {}

local EVENT_LOOP = { now_ms = function() return 0 end, schedule = function(handler) handler() end }

local function create_settings(text)
	local settings = program_settings.new({ settings_file_name = "settings.toml", description = { names = {}, initially_expanded_paths = {}, has_all = true }, now_ms = function() return 0 end, wake = function() end, told = function(message) error(message, 0) end, problem = function() end,
		read = function() return text end, write = function(new_text, on_written)
			text = new_text
			on_written(true, "")
		end })
	return settings, function()
		settings.flush()
		return text or ""
	end
end

-- only_file_name: nil: the whole folder is shared.
local function share_pictures_folder(text_for_everything, text_of_device, can_change_settings_for_everything, only_file_name, text_of_computer)
	local for_everything, read_text_for_everything = create_settings(text_for_everything)
	local of_device, read_text_of_device = create_settings(text_of_device)
	local of_computer = create_settings(text_of_computer)
	local translation = shared_address_translation.create_shared_address_translation({ address_resource_client = resource_client, shared_folder_path = "/home/somebody/pictures", address_of_shared_folder = "shared", only_file_name = only_file_name })
	local access, describe_settings_documents, list_background_picture_paths = serving_settings_documents.create_device_settings_access({ settings_for_everything = for_everything, list_settings_documents_of_computer = function()
		return { { settings_document_id = "everything", document_fields = for_everything.fields() }, { settings_document_id = "device", document_fields = of_computer.fields() } }
	end, settings_of_device = of_device, can_change_settings_for_everything = can_change_settings_for_everything,
		address_key_from_path = translation.find_address_of_path, path_from_address_key = translation.find_path_of_address, background_picture_name_from_path = function(path) return "name of " .. #path end, response_event_loop = EVENT_LOOP })
	-- Returns "done", or why it isn't possible.
	local function change(settings_document_id, names, value)
		local result = nil
		access.change_settings_from_device({ settings_document_id = settings_document_id, setting_changes = { { setting_path_names = names, value_json = value ~= nil and json.serialize_surrogateescape(value) or nil } } }, function(change_result) result = change_result end)
		return result.discriminator == "done" and "done" or result.error_message
	end
	local function read(settings_document_id)
		for _, document in ipairs(describe_settings_documents().settings_documents) do if document.settings_document_id == settings_document_id then return document.fields_json, document.can_device_change end end
	end
	return { change = change, read = read, translation = translation, list_background_picture_paths = list_background_picture_paths, read_text_for_everything = read_text_for_everything, read_text_of_device = read_text_of_device }
end

function T.what_the_page_does_not_use_is_neither_sent_nor_changed()
	local shared = share_pictures_folder('[sharing]\nport = 9000\n[saved_servers.Work]\naddress = "sftp://somebody@example.org/"\n[appearance.default]\ntext_scale = 2\n[presets.A.sharing]\nport = 1', nil, true)
	local sent = shared.read("everything")
	assert(sent:find("text_scale", 1, true) and not sent:find("sharing", 1, true) and not sent:find("example.org", 1, true), sent)
	for _, names in ipairs({ { "sharing", "port" }, { "saved_servers", "Work", "address" }, { "presets", "A", "sharing", "port" }, { "key_sounds", "key_sound_pack_folder" } }) do assert(shared.change("everything", names, 1) ~= "done", table.concat(names, ".")) end
	eq(shared.change("everything", { "appearance", "default", "text_scale" }, 3), "done")
	local text = shared.read_text_for_everything()
	assert(text:find("port = 9000", 1, true) and text:find("example.org", 1, true) and text:find("text_scale = 3", 1, true), text)
end

function T.a_device_changes_only_the_documents_it_was_handed()
	local shared = share_pictures_folder("[appearance.default]\ntext_scale = 2", nil, false)
	eq(select(2, shared.read("everything")), false)
	eq(select(2, shared.read("device")), true)
	assert(shared.change("everything", { "appearance", "default", "text_scale" }, 3) ~= "done")
	assert(shared.change("tab", { "appearance", "default", "text_scale" }, 3) ~= "done")
	eq(shared.read_text_for_everything(), "[appearance.default]\ntext_scale = 2")
	eq(shared.change("device", { "appearance", "default", "text_scale" }, 3), "done")
	assert(shared.read_text_of_device():find("text_scale = 3", 1, true))
end

local function create_text_list(...) return { discriminator = "list", items = { ... } } end
local function create_empty_table() return { discriminator = "object", fields = {} } end

function T.what_a_device_cannot_change_it_cannot_change_with_presets_either()
	local text = [=[
enabled_presets = ["Protected"]
[sharing]
allow_changes_without_encryption = true
[presets.Protected.sharing]
allow_changes_without_encryption = false
[presets.Open.sharing]
allow_changes_without_encryption = true
[presets.Open.appearance.default]
text_scale = 2
[presets.Opening]
enabled_presets = ["Open"]
[presets.Harmless.appearance.default]
text_scale = 1.5
[by_type.picture]
enabled_presets = ["Harmless"]
]=]
	local shared = share_pictures_folder(text, nil, true)
	local function refuses(names, value)
		assert(shared.change("everything", names, value) ~= "done", table.concat(names, "."))
		eq(shared.read_text_for_everything(), text)
	end
	refuses({ "enabled_presets" }, nil)
	refuses({ "enabled_presets" }, create_text_list("Protected", "Open"))
	refuses({ "enabled_presets" }, create_text_list("Protected", "Opening"))
	refuses({ "disabled_presets" }, create_text_list("Protected"))
	refuses({ "layer_order" }, create_text_list("everything", "preset:Protected"))
	-- These would only have an effect once a person turns on the other preset.
	refuses({ "presets", "Harmless", "enabled_presets" }, create_text_list("Open"))
	refuses({ "presets", "Harmless", "disabled_presets" }, create_text_list("Protected"))
	refuses({ "presets", "Harmless", "layer_order" }, create_text_list("everything"))
	refuses({ "presets", "Opening", "enabled_presets" }, nil)
	refuses({ "by_type", "picture", "enabled_presets" }, create_text_list("Open"))
	for _, preset_name in ipairs({ "Protected", "Open", "Opening" }) do refuses({ "presets", preset_name }, nil) end
	refuses({ "presets" }, nil)

	eq(shared.change("everything", { "enabled_presets" }, create_text_list("Protected", "Harmless")), "done")
	eq(shared.change("everything", { "layer_order" }, create_text_list("type", "tab", "device", "path", "preset:Harmless", "preset:Protected", "everything")), "done")
	eq(shared.change("everything", { "presets", "Open", "appearance", "default", "text_scale" }, 3), "done")
end

function T.the_order_of_layers_does_not_change_what_a_device_cannot_change()
	-- With everything first, sharing would no longer be as this computer has it.
	local shared = share_pictures_folder("[sharing]\nport = 9000\n", nil, true, nil, "[sharing]\nport = 9001\n")
	assert(shared.change("everything", { "layer_order" }, create_text_list("everything")) ~= "done")
	eq(shared.change("everything", { "layer_order" }, create_text_list("type", "path", "tab", "device", "everything")), "done")
end

function T.presets_keep_what_the_device_does_not_get()
	local shared = share_pictures_folder('[presets.A.sharing]\nport = 9001\n[presets.B.appearance.default]\ntext_scale = 2\n[presets.C.sharing]\nport = 9002\n[presets.C.appearance.default]\ntext_scale = 2\n', nil, true)
	local sent = shared.read("everything")
	assert(sent:find('"A":{}', 1, true), sent)
	eq(shared.change("everything", { "presets", "A", "appearance" }, create_empty_table()), "done")
	eq(shared.change("everything", { "presets", "C", "appearance", "default", "text_scale" }, nil), "done")
	eq(shared.change("everything", { "presets", "C" }, create_empty_table()), "done")
	-- A preset stays when its last setting goes, and can be removed if nothing else is in it.
	eq(shared.change("everything", { "presets", "B", "appearance", "default", "text_scale" }, nil), "done")
	assert(shared.read("everything"):find('"B":{', 1, true))
	eq(shared.change("everything", { "presets", "B" }, nil), "done")
	assert(not shared.read("everything"):find('"B"', 1, true))
	local text = shared.read_text_for_everything()
	assert(text:find("port = 9001", 1, true) and text:find("port = 9002", 1, true), text)
end

function T.paths_are_addresses_in_the_page()
	local shared = share_pictures_folder('[appearance.by_path."/home/somebody/pictures/sea/a.png"]\ntext_scale = 2\n[appearance.by_path."/home/somebody/secret.txt"]\ntext_scale = 3', nil, true)
	local sent = shared.read("everything")
	assert(not sent:find("somebody", 1, true) and not sent:find("secret", 1, true), sent)
	local address = shared.translation.find_address_of_path("/home/somebody/pictures/sea/a.png")
	eq(shared.translation.find_path_of_address(address), "/home/somebody/pictures/sea/a.png")
	assert(sent:find(json.serialize_text(address), 1, true), sent)
	eq(shared.change("everything", { "appearance", "by_path", address, "text_scale" }, 1.5), "done")
	assert(shared.change("everything", { "appearance", "by_path", "/home/somebody/secret.txt", "text_scale" }, 1) ~= "done")
	local text = shared.read_text_for_everything()
	assert(text:find("text_scale = 1.5", 1, true) and text:find("secret.txt", 1, true) and text:find("text_scale = 3", 1, true), text)
end

function T.addresses_do_not_lead_out_of_what_is_shared()
	local whole_folder = share_pictures_folder(nil, nil, true).translation
	for _, name in ipairs({ "..", ".", "a/b", "a\0b" }) do eq(whole_folder.find_path_of_address(resources.in_folder(resource_client, "shared", name)), nil) end
	eq(whole_folder.find_path_of_address("elsewhere"), nil)
	eq(whole_folder.find_address_of_path("/home/somebody/pictures2/a.png"), nil)
	local single_file = share_pictures_folder(nil, nil, true, "a.png").translation
	assert(single_file.find_address_of_path("/home/somebody/pictures/a.png"))
	eq(single_file.find_address_of_path("/home/somebody/pictures/b.png"), nil)
	eq(single_file.find_address_of_path("/home/somebody/pictures"), nil)
	eq(single_file.find_path_of_address(whole_folder.find_address_of_path("/home/somebody/pictures/b.png")), nil)
end

function T.background_pictures_are_only_names_in_the_page()
	local shared = share_pictures_folder('[appearance.default.background_picture]\npath = "/home/somebody/wall.png"', nil, true)
	assert(not shared.read("everything"):find("wall.png", 1, true))
	eq(shared.list_background_picture_paths()["name of 23"], "/home/somebody/wall.png")
	-- Otherwise a browser could get any picture of the computer.
	assert(shared.change("device", { "appearance", "default", "background_picture", "path" }, "/home/somebody/private.png") ~= "done")
	eq(shared.change("device", { "appearance", "default", "background_picture", "path" }, "name of 23"), "done")
	assert(shared.read_text_of_device():find("/home/somebody/wall.png", 1, true))
end

function T.invalid_values_are_refused()
	local shared = share_pictures_folder(nil, nil, true)
	assert(shared.change("device", { "appearance", "default", "text_scale" }, 100) ~= "done")
	assert(shared.change("device", { "appearance", "default", "no_such_setting" }, 1) ~= "done")
	assert(shared.change("device", {}, 1) ~= "done")
	eq(shared.read_text_of_device(), "")
end

return T
