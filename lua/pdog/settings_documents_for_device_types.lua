-- From lua/pdog/settings_documents_for_device.lua. Made by lua/web/codecs_from_annotations/write_codecs.lua: don't change it here.
local type_descriptions = require("web.type_descriptions")

local own_types = {
	["pdog.settings_documents_for_device.SettingsDocumentForDevice"] = { discriminator = "record",
		fields = {
			{ name = "settings_document_id", data_type = { discriminator = "text", sensitivity = "nothing private" } },
			{ name = "fields_json", data_type = { discriminator = "text", sensitivity = "content" } },
			{ name = "can_device_change", data_type = { discriminator = "yes or no" } },
		},
		functions = {},
		key_field_name = nil, extended_type_names = {  } },
	["pdog.settings_documents_for_device.SettingsDocumentsForDevice"] = { discriminator = "record",
		fields = {
			{ name = "settings_documents", data_type = { discriminator = "list", element_type = { discriminator = "type", name = "pdog.settings_documents_for_device.SettingsDocumentForDevice" } } },
		},
		functions = {},
		key_field_name = nil, extended_type_names = {  } },
	["pdog.settings_documents_for_device.SettingChangeFromDevice"] = { discriminator = "record",
		fields = {
			{ name = "setting_path_names", data_type = { discriminator = "list", element_type = { discriminator = "text", sensitivity = "nothing private" } } },
			{ name = "value_json", data_type = { discriminator = "optional", value_type = { discriminator = "text", sensitivity = "content" } } },
		},
		functions = {},
		key_field_name = nil, extended_type_names = {  } },
	["pdog.settings_documents_for_device.SettingsDocumentChangeFromDevice"] = { discriminator = "record",
		fields = {
			{ name = "settings_document_id", data_type = { discriminator = "text", sensitivity = "nothing private" } },
			{ name = "setting_changes", data_type = { discriminator = "list", element_type = { discriminator = "type", name = "pdog.settings_documents_for_device.SettingChangeFromDevice" } } },
		},
		functions = {},
		key_field_name = nil, extended_type_names = {  } },
	["pdog.settings_documents_for_device.SettingsDocumentsChanged"] = { discriminator = "record",
		fields = {},
		functions = {},
		key_field_name = nil, extended_type_names = {  } },
	["pdog.settings_documents_for_device.DeviceSettingsAccess"] = { discriminator = "record",
		fields = {},
		functions = {
			{ name = "read_settings_documents", side_effects = "reads", can_destroy_data = false, response_type = "called", parameter_type = nil, result_type = { discriminator = "type", name = "pdog.settings_documents_for_device.SettingsDocumentsForDevice" }, is_optional = false },
			{ name = "subscribe_to_settings_changes", side_effects = "reads", can_destroy_data = false, response_type = "followed", parameter_type = nil, result_type = { discriminator = "type", name = "pdog.settings_documents_for_device.SettingsDocumentsChanged" }, is_optional = false },
			{ name = "change_settings_from_device", side_effects = "can repeat", can_destroy_data = false, response_type = "called", parameter_type = { discriminator = "type", name = "pdog.settings_documents_for_device.SettingsDocumentChangeFromDevice" }, result_type = { discriminator = "nothing" }, is_optional = false },
		},
		key_field_name = nil, extended_type_names = {  } },
} --: is(own_types, type_descriptions.TypeDescriptions)

return type_descriptions.merge(own_types, {  })
