-- From lua/pdog/settings_documents_for_device.lua. Made by lua/web/codecs_from_annotations/write_codecs.lua: don't change it here.
local codec = require("web.codec")
local settings_documents_for_device = require("pdog.settings_documents_for_device")
local json = require("web.json")
local json_validation = require("web.json_validation")
local weak_maps = require("web.weak_map")

-- Changes when the types change, so that cached responses of other types aren't decoded.
local TYPES_HASH = "cd5d6149"
local M = {}
-- On the computer, the object of each registered object. In the page, the address of each object.
local DeviceSettingsAccess_by_registered_object = weak_maps.create() --: is(DeviceSettingsAccess_by_registered_object, weak_maps.WeakTable(codec.RegisteredObject, settings_documents_for_device.DeviceSettingsAccess))
local DeviceSettingsAccess_addresses = weak_maps.create() --: is(DeviceSettingsAccess_addresses, weak_maps.WeakTable(settings_documents_for_device.DeviceSettingsAccess, String))

function M.SettingsDocumentForDevice(_)
	--: is(_, codec.Endpoint)
	--: returns(codec.JsonCodec(settings_documents_for_device.SettingsDocumentForDevice))
	local function write(value, path)
		--: is(value, settings_documents_for_device.SettingsDocumentForDevice)
		--: is(path, String)
		--: returns(json.Json)
		return codec.create_json_object_without_null_fields({ { json_field_name = "settings_document_id", json_field_value = codec.text.write(value.settings_document_id, path .. "/settings_document_id") }, { json_field_name = "fields_json", json_field_value = codec.content.write(value.fields_json, path .. "/fields_json") }, { json_field_name = "can_device_change", json_field_value = codec.boolean.write(value.can_device_change, path .. "/can_device_change") } })
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(settings_documents_for_device.SettingsDocumentForDevice)
		local fields = json_validation.expect_fields(value)
		return { settings_document_id = codec.text.read(fields.settings_document_id), fields_json = codec.content.read(fields.fields_json), can_device_change = codec.boolean.read(fields.can_device_change) }
	end
	local function key_from_value()
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.SettingsDocumentsForDevice(endpoint)
	--: is(endpoint, codec.Endpoint)
	--: returns(codec.JsonCodec(settings_documents_for_device.SettingsDocumentsForDevice))
	local function write(value, path)
		--: is(value, settings_documents_for_device.SettingsDocumentsForDevice)
		--: is(path, String)
		--: returns(json.Json)
		return codec.create_json_object_without_null_fields({ { json_field_name = "settings_documents", json_field_value = codec.list(M.SettingsDocumentForDevice(endpoint), endpoint).write(value.settings_documents, path .. "/settings_documents") } })
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(settings_documents_for_device.SettingsDocumentsForDevice)
		local fields = json_validation.expect_fields(value)
		return { settings_documents = codec.list(M.SettingsDocumentForDevice(endpoint), endpoint).read(fields.settings_documents) }
	end
	local function key_from_value()
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.SettingChangeFromDevice(endpoint)
	--: is(endpoint, codec.Endpoint)
	--: returns(codec.JsonCodec(settings_documents_for_device.SettingChangeFromDevice))
	local function write(value, path)
		--: is(value, settings_documents_for_device.SettingChangeFromDevice)
		--: is(path, String)
		--: returns(json.Json)
		return codec.create_json_object_without_null_fields({ { json_field_name = "setting_path_names", json_field_value = codec.list(codec.text, endpoint).write(value.setting_path_names, path .. "/setting_path_names") }, { json_field_name = "value_json", json_field_value = codec.optional(codec.content).write(value.value_json, path .. "/value_json") } })
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(settings_documents_for_device.SettingChangeFromDevice)
		local fields = json_validation.expect_fields(value)
		return { setting_path_names = codec.list(codec.text, endpoint).read(fields.setting_path_names), value_json = codec.optional(codec.content).read(fields.value_json) }
	end
	local function key_from_value()
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.SettingsDocumentChangeFromDevice(endpoint)
	--: is(endpoint, codec.Endpoint)
	--: returns(codec.JsonCodec(settings_documents_for_device.SettingsDocumentChangeFromDevice))
	local function write(value, path)
		--: is(value, settings_documents_for_device.SettingsDocumentChangeFromDevice)
		--: is(path, String)
		--: returns(json.Json)
		return codec.create_json_object_without_null_fields({ { json_field_name = "settings_document_id", json_field_value = codec.text.write(value.settings_document_id, path .. "/settings_document_id") }, { json_field_name = "setting_changes", json_field_value = codec.list(M.SettingChangeFromDevice(endpoint), endpoint).write(value.setting_changes, path .. "/setting_changes") } })
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(settings_documents_for_device.SettingsDocumentChangeFromDevice)
		local fields = json_validation.expect_fields(value)
		return { settings_document_id = codec.text.read(fields.settings_document_id), setting_changes = codec.list(M.SettingChangeFromDevice(endpoint), endpoint).read(fields.setting_changes) }
	end
	local function key_from_value()
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.SettingsDocumentsChanged(_)
	--: is(_, codec.Endpoint)
	--: returns(codec.JsonCodec(settings_documents_for_device.SettingsDocumentsChanged))
	local function write(_, _)
		--: is(_, settings_documents_for_device.SettingsDocumentsChanged); is(_, String)
		--: returns(json.Json)
		return codec.create_json_object_without_null_fields({  })
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(settings_documents_for_device.SettingsDocumentsChanged)
		json_validation.expect_fields(value)
		return {  }
	end
	local function key_from_value()
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.DeviceSettingsAccess(endpoint)
	--: is(endpoint, codec.Endpoint)
	--: returns(codec.JsonCodec(settings_documents_for_device.DeviceSettingsAccess))
	local function write(value, path)
		--: is(value, settings_documents_for_device.DeviceSettingsAccess)
		--: is(path, String)
		--: returns(json.Json)
		local address = DeviceSettingsAccess_addresses.get(value)
		if address then return codec.create_json_reference(address, {  }) end
		local remote_methods = {} --: is(remote_methods, Map(String, codec.RemoteMethod))
		local read_settings_documents_function = value.read_settings_documents
		remote_methods["read_settings_documents"] = { side_effects = "reads", call = function(_, result_path, callback)
			return codec.serve_call(read_settings_documents_function, M.SettingsDocumentsForDevice(endpoint), result_path, callback)
		end }
		local subscribe_to_settings_changes_function = value.subscribe_to_settings_changes
		remote_methods["subscribe_to_settings_changes"] = { side_effects = "reads", call = codec.reject_subscription_only_call, subscribe_to_events = function(result_path, callback) return codec.serve_subscription(subscribe_to_settings_changes_function, M.SettingsDocumentsChanged(endpoint), result_path, callback) end }
		local change_settings_from_device_function = value.change_settings_from_device
		remote_methods["change_settings_from_device"] = { side_effects = "can repeat", call = function(json_value, result_path, callback)
			local argument = M.SettingsDocumentChangeFromDevice(endpoint).read(json_value)
			return codec.serve_call(function(on_result) return change_settings_from_device_function(argument, on_result) end, codec.no_value, result_path, callback)
		end }
		local registered_object = endpoint.register_object(path, "pdog.settings_documents_for_device.DeviceSettingsAccess", codec.create_json_object_without_null_fields({  }), remote_methods)
		DeviceSettingsAccess_by_registered_object.set(registered_object, value)
		return registered_object.object_json_value
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(settings_documents_for_device.DeviceSettingsAccess)
		local fields = json_validation.expect_fields(value)
		local address = json_validation.expect_text(fields.at)
		if json_validation.is_null_or_missing(fields.can) then
			local registered_object = endpoint.find_object(address)
			return registered_object and DeviceSettingsAccess_by_registered_object.get(registered_object) or json_validation.reject("DeviceSettingsAccess")
		end
		local remote_object = {
			read_settings_documents = function(callback) return codec.call_remote_method(endpoint, address, "read_settings_documents", "reads", nil, M.SettingsDocumentsForDevice(endpoint), callback) end,
			subscribe_to_settings_changes = function(listener) return codec.subscribe_to_remote_events(endpoint, address, "subscribe_to_settings_changes", M.SettingsDocumentsChanged(endpoint), listener) end,
			change_settings_from_device = function(argument, callback) return codec.call_remote_method(endpoint, address, "change_settings_from_device", "can repeat", M.SettingsDocumentChangeFromDevice(endpoint).write(argument, ""), codec.no_value, callback) end,
		} --: is(remote_object, settings_documents_for_device.DeviceSettingsAccess)
		DeviceSettingsAccess_addresses.set(remote_object, address)
		return remote_object
	end
	local function key_from_value()
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

return M
