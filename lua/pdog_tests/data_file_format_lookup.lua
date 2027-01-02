-- find_data_file_format_by_file_name(file_name) -> the declared_state.data_file_entries format of a file with this name.
local data_file_entries = require("declared_state.data_file_entries")
local languages = require("data.languages")

return function(file_name)
	local found = assert(languages.find_format_by_file_name(file_name))
	return assert(data_file_entries.find_data_file_format(found.id, found.language))
end
