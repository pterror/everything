-- The settings of single devices, each in a file of its own in the program's state: those of this device, and of each browser that something is shared with (docs/settings.md, "Layers").
local app_settings = require("pdog.settings")
local cascades = require("pdog.settings_cascade")
local settings_editors = require("pdog.settings_editor")
local look_changes = require("pdog.appearance_changes")
local look_layers = require("pdog.appearance_layers")
--: local declared = require("data.declared")
--: local descriptions = require("data.description")
--: local results = require("results")
--: local save_queues = require("files.save_queue")

-- read_state_file(name), replace_state_file(name, bytes, on_replaced): name: relative to the state folder. on_replaced gets whether it worked, and why not. remove_state_file(name): returns why it can't be removed, or nil.
--: DeviceSettingsFileDependencies = {
--:   read_state_file = Function({ String }, { Optional(String) }),
--:   replace_state_file = Function({ String, String, save_queues.SaveCallback }, {}),
--:   remove_state_file = Function({ String }, { Optional(String) }),
--:   list_device_settings_file_names = Function({}, { List(String) }),
--:   create_device_settings_folder = Function({}, { Optional(String) }),
--:   settings_description = descriptions.Description,
--:   settings_file_event_loop = results.EventLoop,
--:   log_settings_file_error = Function({ String }, {}),
--:   show_settings_of_this_device_error = Function({ String }, {}),
--: }
--: is_data_type(DeviceSettingsFileDependencies)
-- get_settings_of_this_device(): always the same object. get_settings_of_device(device_id): always the same object for a device.
-- copy_settings_to_device(from_device_id, to_device_id): for a browser that got another id.
--: DeviceSettingsFiles = {
--:   get_settings_of_this_device = Function({}, { app_settings.Settings }),
--:   get_settings_of_device = Function({ String }, { app_settings.Settings }),
--:   copy_settings_to_device = Function({ String, String }, {}),
--:   remove_settings_of_devices = Function({ List(String) }, {}),
--:   update_moved_addresses_of_devices = Function({ Function({ String }, { Optional(String) }) }, {}),
--:   save_settings_of_devices = Function({}, {}),
--: }
--: is_data_type(DeviceSettingsFiles)

return function(dependencies)
	--: is(dependencies, DeviceSettingsFileDependencies)
	--: returns(DeviceSettingsFiles)
	local settings_by_device_id = {} --: is(settings_by_device_id, Map(String, app_settings.Settings))
	local function create_settings(file_name, name_for_messages, tell)
		--: is(file_name, String); is(name_for_messages, String); is(tell, Function({ String }, {}))
		--: returns(app_settings.Settings)
		local state_file_name = "device_settings/" .. file_name .. ".toml"
		return app_settings.new({ settings_file_name = name_for_messages, problem = function() return nil end, description = dependencies.settings_description, now_ms = dependencies.settings_file_event_loop.now_ms, wake = dependencies.settings_file_event_loop.schedule, told = tell,
			read = function() return dependencies.read_state_file(state_file_name) end, write = function(bytes, on_written)
				local folder_error = dependencies.create_device_settings_folder()
				if folder_error then return on_written(false, folder_error) end
				dependencies.replace_state_file(state_file_name, bytes, function(is_replaced, error_message) on_written(is_replaced, error_message and "Can't save " .. name_for_messages .. ": " .. error_message or "") end)
			end })
	end
	local settings_of_this_device = create_settings("this_device", "the settings of this device", dependencies.show_settings_of_this_device_error)
	local function get_settings_of_device(device_id)
		--: is(device_id, String)
		--: returns(app_settings.Settings)
		local settings = settings_by_device_id[device_id] or create_settings("browser-" .. device_id, "the settings of a connected browser", dependencies.log_settings_file_error)
		settings_by_device_id[device_id] = settings
		return settings
	end
	local function remove_settings_of_device(device_id)
		--: is(device_id, String)
		--: returns()
		-- So that nothing is left to be written later, which would bring the file back.
		get_settings_of_device(device_id).flush()
		settings_by_device_id[device_id] = nil
		local state_file_name = "device_settings/browser-" .. device_id .. ".toml"
		local error_message = dependencies.read_state_file(state_file_name) and dependencies.remove_state_file(state_file_name)
		if error_message then dependencies.log_settings_file_error("Can't remove the settings of a browser: " .. error_message) end
	end
	return { get_settings_of_this_device = function() return settings_of_this_device end, get_settings_of_device = get_settings_of_device, copy_settings_to_device = function(from_device_id, to_device_id)
		local changes = {} --: is(changes, List(declared.Change))
		for name, value in pairs(get_settings_of_device(from_device_id).fields()) do changes[#changes + 1] = { names = { name }, value = value } end
		local error_message = get_settings_of_device(to_device_id).change(changes)
		if error_message then dependencies.log_settings_file_error("Can't keep the settings of a browser that used another link: " .. error_message) end
	end, remove_settings_of_devices = function(device_ids)
		for _, device_id in ipairs(device_ids) do remove_settings_of_device(device_id) end
	end, update_moved_addresses_of_devices = function(find_moved_address)
		for _, file_name in ipairs(dependencies.list_device_settings_file_names()) do
			local device_id = file_name:match("^browser%-(%x+)%.toml$")
			if device_id then get_settings_of_device(device_id) end
		end
		for _, settings in pairs(settings_by_device_id) do
			-- The document of a single device, as if there were no other.
			local settings_document_store = { list_settings_documents = function() return { { settings_document_id = cascades.SETTINGS_OF_DEVICE_ID, document_fields = settings.fields() } } end, can_change_settings_document = function() return true end,
				change_settings_document = function(_, changes) return settings.change(changes) end, refresh_settings_documents = settings.again } --: is(settings_document_store, settings_editors.SettingsDocumentStore)
			local appearance_editor = look_changes.new({ appearance_layers = look_layers.new({}), settings_editor = settings_editors.create_settings_editor({ settings_document_store = settings_document_store }) })
			local error_message = appearance_editor.update_moved_addresses(find_moved_address)
			if error_message then dependencies.log_settings_file_error("The settings of a browser can't be changed: " .. error_message) end
		end
	end, save_settings_of_devices = function() for _, settings in pairs(settings_by_device_id) do settings.flush() end end }
end
