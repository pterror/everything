-- What tests of folders/folder.lua do with one, in a world of lua/pdog_tests/neighbors.lua:
--   list_folder_entries_by_name(world, folder) -> { [name] = the placed entry }, an error if a name is there twice
--   describe_folder_entries(world, folder) -> such as "file a, folder b", sorted by name
--   add_file_to_folder(world, folder, name, content) -> the placed file
--   read_file_content(world, placed_or_file) -> the file's content
local results = require("results")

local function list_folder_entries_by_name(world, folder)
	local entries_by_name = {}
	for _, entry in ipairs(world.value(function(told) return results.list_all_ignoring_data_losses(folder.list, told) end)) do
		assert(not entries_by_name[entry.name], entry.name .. " is there twice")
		entries_by_name[entry.name] = entry
	end
	return entries_by_name
end

return {
	list_folder_entries_by_name = list_folder_entries_by_name,
	describe_folder_entries = function(world, folder)
		local descriptions = {}
		for name, entry in pairs(list_folder_entries_by_name(world, folder)) do descriptions[#descriptions + 1] = entry.discriminator .. " " .. name end
		table.sort(descriptions)
		return table.concat(descriptions, ", ")
	end,
	add_file_to_folder = function(world, folder, name, content) return world.value(function(told) return folder.add_file({ name = name, content = content }, told) end) end,
	read_file_content = function(world, placed_or_file) return world.value((placed_or_file.file or placed_or_file).read) end,
}
