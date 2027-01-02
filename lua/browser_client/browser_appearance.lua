-- The settings documents (pdog.settings_cascade) in the web page. The computer keeps them, also those of this device (pdog.settings_documents_for_device). A change is shown immediately and then sent.
-- Earlier versions kept what was changed in the page in the browser's storage. That is copied to the computer once, and stays in the browser as it was.
local browsers = require("web.browser")
local cascades = require("pdog.settings_cascade")
local declared = require("data.declared")
local json = require("web.json")
local results = require("results")
local settings_documents_for_device = require("pdog.settings_documents_for_device")
local settings_editors = require("pdog.settings_editor")
local values = require("web.json_validation")

local M = {}

--: local Fields = declared.Fields
-- first_settings_documents: as the page came with them. share_name: what the shared thing is called, as the earlier versions used it. on_settings_changed: also called when something was changed on the computer or by another device.
-- show_settings_error: for the person.
--: PageSettingsDependencies = {
--:   page_window = browsers.Window,
--:   first_settings_documents = settings_documents_for_device.SettingsDocumentsForDevice,
--:   share_name = String,
--:   on_settings_changed = Function({}, {}),
--:   show_settings_error = Function({ String }, {}),
--:   log_settings_message = Function({ String }, {}),
--: }
--: is_data_type(PageSettingsDependencies)
-- connect_to_computer: called once the page has the access. remove_settings_of_device: all of them.
--: PageSettings = {
--:   settings_document_store = settings_editors.SettingsDocumentStore,
--:   connect_to_computer = Function({ settings_documents_for_device.DeviceSettingsAccess }, {}),
--:   remove_settings_of_this_device = Function({}, {}),
--:   has_settings_of_this_device = Function({}, { Boolean }),
--: }
--: is_data_type(PageSettings); extends(PageSettings, settings_editors.SettingsEditorDependencies)
-- The keys that earlier versions used: this one for all shares, and with the name of the share for what was set for single files and folders.
local EARLIER_STORAGE_KEY, COPIED_STORAGE_KEY = "settings", "settings copied to the computer"

local function read_document(document)
	--: is(document, settings_documents_for_device.SettingsDocumentForDevice)
	--: returns(cascades.SettingsDocument)
	return { settings_document_id = document.settings_document_id, document_fields = values.expect_fields(json.parse_surrogateescape(document.fields_json)) }
end

function M.create_page_settings(dependencies)
	--: is(dependencies, PageSettingsDependencies)
	--: returns(PageSettings)
	local storage, location = dependencies.page_window.localStorage, dependencies.page_window.location
	local documents, can_change = {}, {} --: is(documents, List(cascades.SettingsDocument)); is(can_change, Set(String))
	local device_settings_access = nil --: is(device_settings_access, Optional(settings_documents_for_device.DeviceSettingsAccess))
	-- Those that the computer hasn't confirmed yet, in order. The first one is being sent.
	local unsent_changes, is_sending = {}, false --: is(unsent_changes, List(settings_documents_for_device.SettingsDocumentChangeFromDevice))

	local function apply(settings_document_id, changes)
		--: is(settings_document_id, String); is(changes, List(declared.Change))
		--: returns()
		local new_documents = {} --: is(new_documents, List(cascades.SettingsDocument))
		for _, document in ipairs(documents) do
			local new_document = document --: is(new_document, cascades.SettingsDocument)
			if document.settings_document_id == settings_document_id then new_document = { settings_document_id = settings_document_id, document_fields = declared.apply_changes(document.document_fields, changes) } end
			new_documents[#new_documents + 1] = new_document
		end
		documents = new_documents
	end
	local function use_documents(new_documents)
		--: is(new_documents, settings_documents_for_device.SettingsDocumentsForDevice)
		--: returns()
		documents, can_change = {}, {}
		for _, document in ipairs(new_documents.settings_documents) do
			documents[#documents + 1] = read_document(document)
			can_change[document.settings_document_id] = document.can_device_change or nil
		end
	end
	local is_readable, reading_error = pcall(function() use_documents(dependencies.first_settings_documents) end)
	if not is_readable then dependencies.log_settings_message("Can't read the settings, so the usual appearance is shown. " .. tostring(reading_error)) end

	local function read_again()
		--: returns()
		local access = device_settings_access
		if not access or #unsent_changes > 0 then return end
		access.read_settings_documents(function(result)
			-- What was changed here in the meantime is sent first, and then they're read again.
			if result.discriminator ~= "done" or #unsent_changes > 0 then return end
			use_documents(result.value)
			dependencies.on_settings_changed()
		end)
	end
	local function send_next_change()
		--: returns()
		local access, change = device_settings_access, unsent_changes[1]
		if not access or not change or is_sending then return end
		is_sending = true
		access.change_settings_from_device(change, function(result)
			is_sending = false
			table.remove(unsent_changes, 1)
			if #unsent_changes > 0 then send_next_change() else read_again() end
			if result.discriminator ~= "done" then return dependencies.show_settings_error("The settings weren't saved: " .. results.error_message_from_result(result)) end
		end)
	end
	local function change_settings_document(settings_document_id, changes)
		--: is(settings_document_id, String); is(changes, List(declared.Change))
		--: returns(Optional(String))
		local stored_document_id, first_names = cascades.stored_document_from_id(settings_document_id)
		if not can_change[stored_document_id] then return "This device can only change its own settings." end
		local all, setting_changes = {}, {} --: is(all, List(declared.Change)); is(setting_changes, List(settings_documents_for_device.SettingChangeFromDevice))
		for i, change in ipairs(changes) do
			local names, value, value_json = settings_editors.join_names(first_names, change.names), change.value, nil --: is(value_json, Optional(String))
			if value ~= nil then value_json = json.serialize_surrogateescape(value) end
			all[i], setting_changes[i] = { names = names, value = value }, { setting_path_names = names, value_json = value_json }
		end
		apply(stored_document_id, all)
		unsent_changes[#unsent_changes + 1] = { settings_document_id = stored_document_id, setting_changes = setting_changes }
		dependencies.on_settings_changed()
		send_next_change()
		return nil
	end
	local function read_settings_of_device()
		--: returns(Fields)
		local document = cascades.find_settings_document(documents, cascades.SETTINGS_OF_DEVICE_ID)
		return document and document.document_fields or {}
	end

	local function read_earlier_appearance(storage_key)
		--: is(storage_key, String)
		--: returns(Fields)
		local text = storage.getItem(storage_key)
		if not text then return {} end
		local is_valid, fields = pcall(function() return declared.fields_at(values.expect_fields(json.parse(text)), { "appearance" }) end)
		return is_valid and fields or {}
	end
	-- Each connection has a path of its own, and the computer keeps the settings of each.
	local function copy_settings_of_earlier_versions(access)
		--: is(access, settings_documents_for_device.DeviceSettingsAccess)
		--: returns()
		local copied_key = COPIED_STORAGE_KEY .. " " .. location.pathname
		if storage.getItem(copied_key) then return end
		local general, of_share = read_earlier_appearance(EARLIER_STORAGE_KEY), read_earlier_appearance(EARLIER_STORAGE_KEY .. " " .. dependencies.share_name)
		local setting_changes = {} --: is(setting_changes, List(settings_documents_for_device.SettingChangeFromDevice))
		local function add(names, value)
			--: is(names, List(String)); is(value, Optional(json.Json))
			--: returns()
			-- What has been set on the computer for this device since then counts.
			if value ~= nil and declared.find_value(read_settings_of_device(), names) == nil then setting_changes[#setting_changes + 1] = { setting_path_names = names, value_json = json.serialize_surrogateescape(value) } end
		end
		for name, value in pairs(general) do if name ~= "by_path" then add({ "appearance", name }, value) end end
		for name, value in pairs(declared.fields_at(of_share, { "by_path" })) do add({ "appearance", "by_path", name }, value) end
		local function remember()
			--: returns()
			pcall(function() storage.setItem(copied_key, "yes") end)
		end
		if #setting_changes == 0 then return remember() end
		access.change_settings_from_device({ settings_document_id = cascades.SETTINGS_OF_DEVICE_ID, setting_changes = setting_changes }, function(result)
			if result.discriminator ~= "done" then return dependencies.log_settings_message("Can't copy the settings that this browser kept to the computer. " .. results.error_message_from_result(result)) end
			remember()
			read_again()
		end)
	end

	return { settings_document_store = { list_settings_documents = function() return documents end, can_change_settings_document = function(settings_document_id) return can_change[settings_document_id] == true end, change_settings_document = change_settings_document,
		refresh_settings_documents = function() end }, connect_to_computer = function(access)
		device_settings_access = access
		access.subscribe_to_settings_changes({ on_started = read_again, on_event = function() read_again() end, on_interrupted = function() end })
		copy_settings_of_earlier_versions(access)
		send_next_change()
	end, remove_settings_of_this_device = function()
		local changes = {} --: is(changes, List(declared.Change))
		for name in pairs(read_settings_of_device()) do changes[#changes + 1] = { names = { name }, value = nil } end
		local error_message = change_settings_document(cascades.SETTINGS_OF_DEVICE_ID, changes)
		if error_message then dependencies.show_settings_error(error_message) end
	end, has_settings_of_this_device = function() return next(read_settings_of_device()) ~= nil end }
end

return M
