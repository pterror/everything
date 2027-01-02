-- The JSON Schema of the settings file, which other editors read (docs/settings.md).
--
--   write_settings_schema_file_if_outdated(path, program_files_id, name_suggestions_by_list_name, settings_data_type, saving, log_message)
--     program_files_id: changes with the files of the program. nil: nobody knows whether they have changed, so the schema is created to compare it
--     name_suggestions_by_list_name: as in data.declared, with which settings_data_type was made
local create_json_schema = require("data.schema_of")
--: local declared = require("data.declared")
local json = require("web.json")
local hash = require("web.hash")
--: local save_queue = require("files.save_queue")
--: local types = require("net.service_types")

local function calculate_inputs_hash(program_files_id, name_suggestions_by_list_name)
	--: is(program_files_id, String); is(name_suggestions_by_list_name, Map(String, List(declared.NameSuggestion)))
	--: returns(String)
	local list_names, lines = {}, { program_files_id } --: is(list_names, List(String)); is(lines, List(String))
	for list_name in pairs(name_suggestions_by_list_name) do list_names[#list_names + 1] = list_name end
	table.sort(list_names)
	for _, list_name in ipairs(list_names) do
		lines[#lines + 1] = "list " .. list_name
		for _, suggestion in ipairs(name_suggestions_by_list_name[list_name] or {}) do lines[#lines + 1] = suggestion.name .. "\t" .. (suggestion.description or "") end
	end
	return hash.hex_from_bytes(hash.sha256(table.concat(lines, "\n")))
end

return function(path, program_files_id, name_suggestions_by_list_name, settings_data_type, saving, log_message)
	--: is(path, String); is(program_files_id, Optional(String)); is(name_suggestions_by_list_name, Map(String, List(declared.NameSuggestion)))
	--: is(settings_data_type, types.DataType); is(saving, save_queue.SaveQueue); is(log_message, Function({ String }, {}))
	--: returns()
	-- Creating the schema takes about 80 ms and 50 MB of memory. The serializer sorts the names, so the comment is at the beginning.
	local comment = program_files_id and "Created from " .. calculate_inputs_hash(program_files_id, name_suggestions_by_list_name) or nil
	local expected_start = comment and '{"$comment":"' .. comment .. '"'
	if expected_start and saving.read_range(path, 0, #expected_start) == expected_start then return end
	local text = json.serialize_surrogateescape(create_json_schema(settings_data_type, "Pandora's Glass settings", comment))
	if saving.read(path) ~= text then saving.replace(path, text, function(_, error_message) if error_message then log_message("Can't save " .. path .. ": " .. error_message) end end) end
end
