-- The settings documents (pdog.settings_cascade) that a device uses in the web page: that for everything and its own. pdog.serving_settings_documents implements it on the computer.
local results = require("results")
--: local cascades = require("pdog.settings_cascade")

-- fields_json: the document as a JSON object. Files and folders in it are named by their address in the page. What the page can't use is left out.
--: SettingsDocumentForDevice = { settings_document_id = String, fields_json = results.Content(String), can_device_change = Boolean }
--: SettingsDocumentsForDevice = { settings_documents = List(SettingsDocumentForDevice) }
-- value_json: nil: the setting is removed.
--: SettingChangeFromDevice = { setting_path_names = List(String), value_json = Optional(results.Content(String)) }
--: SettingsDocumentChangeFromDevice = { settings_document_id = String, setting_changes = List(SettingChangeFromDevice) }
--: extends(SettingsDocumentForDevice, cascades.SettingsDocumentReference); extends(SettingsDocumentChangeFromDevice, cascades.SettingsDocumentReference)
--: SettingsDocumentsChanged = {}
local DeviceSettingsAccess = {} --: is_interface(DeviceSettingsAccess)
function DeviceSettingsAccess.read_settings_documents(on_read_settings_documents_result)
	--: is(on_read_settings_documents_result, results.ResultCallback(SettingsDocumentsForDevice))
	--: returns(results.Operation)
end
function DeviceSettingsAccess.subscribe_to_settings_changes(settings_change_listener)
	--: is(settings_change_listener, results.EventListener(SettingsDocumentsChanged))
	--: returns(results.Operation)
end
-- Makes all of the changes or none.
function DeviceSettingsAccess.change_settings_from_device(settings_document_change, on_change_settings_document_result)
	--: is(settings_document_change, SettingsDocumentChangeFromDevice)
	--: is(on_change_settings_document_result, results.ResultCallback(results.NoValue))
	--: returns(results.Operation)
end

local device_settings_access_interface_function_effects = {
	[DeviceSettingsAccess.read_settings_documents] = { changes_nothing_observable = true },
	[DeviceSettingsAccess.subscribe_to_settings_changes] = { changes_nothing_observable = true },
	[DeviceSettingsAccess.change_settings_from_device] = { is_safe_to_repeat = true },
}
--: is(device_settings_access_interface_function_effects, Map(InterfaceMember, results.InterfaceFunctionEffects))

return { DeviceSettingsAccess = DeviceSettingsAccess, device_settings_access_interface_function_effects = device_settings_access_interface_function_effects }
