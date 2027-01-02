-- Finds what a path leads to in any folder, following links as far as they stay in the outermost folder.
--: local folders = require("folders.folder")
local results = require("results")

local M = {}

-- As many as Linux follows (path_resolution(7)).
local MAX_FOLLOWED_LINKS = 40

-- folder_chain_at_path: From the outermost folder to the folder itself. What a ".." in a link leads to is known from it, because a folder doesn't
--   know where it is.
-- Has either the file or the folder.
--: EntryAtPath = { file_entry_at_path = Optional(folders.FileEntry), folder_chain_at_path = Optional(List(folders.Folder)) }

-- Calls back with what the path leads to, or nil if there is nothing, or if a link leads out of the outermost folder, to an absolute path,
-- or in a circle.
-- start_folder_chain: The outermost folder, and the folders from there to the one where the path starts.
-- names_in_path: Without "..".
function M.find_entry_at_path(start_folder_chain, names_in_path, callback)
	--: is(start_folder_chain, List(folders.Folder)); is(names_in_path, List(String)); is(callback, results.ResultCallback(Optional(EntryAtPath)))
	--: returns(results.Operation)
	local operation_sequence, folder_chain, followed_link_count = results.create_operation_sequence(), {}, 0
	--: is(folder_chain, List(folders.Folder))
	for index, folder in ipairs(start_folder_chain) do folder_chain[index] = folder end
	-- The next name is the last item.
	local remaining_names = {} --: is(remaining_names, List(String))
	for index = #names_in_path, 1, -1 do remaining_names[#remaining_names + 1] = names_in_path[index] end

	local function find_next_entry()
		--: returns()
		while remaining_names[#remaining_names] == ".." do
			remaining_names[#remaining_names], folder_chain[#folder_chain] = nil, nil
		end
		local folder, name = folder_chain[#folder_chain], table.remove(remaining_names)
		if not folder then return callback(results.success(nil)) end
		if not name then return callback({ discriminator = "done", value = { file_entry_at_path = nil, folder_chain_at_path = folder_chain } }) end
		operation_sequence.set_current_operation(folder.find_entry_by_name(name, function(find_result)
			if find_result.discriminator ~= "done" then return callback(find_result) end
			local entry = find_result.value
			if entry and entry.discriminator == "file" and #remaining_names == 0 then return callback({ discriminator = "done", value = { file_entry_at_path = entry, folder_chain_at_path = nil } }) end
			if entry and entry.discriminator == "folder" then
				folder_chain[#folder_chain + 1] = entry
				return find_next_entry()
			end
			if not entry or entry.discriminator ~= "link" then return callback(results.success(nil)) end
			followed_link_count = followed_link_count + 1
			local link_target = entry.link_target
			if followed_link_count > MAX_FOLLOWED_LINKS or link_target == "" or link_target:sub(1, 1) == "/" then return callback(results.success(nil)) end
			local names_in_link_target = {} --: is(names_in_link_target, List(String))
			for name_in_link_target in link_target:gmatch("[^/]+") do if name_in_link_target ~= "." then names_in_link_target[#names_in_link_target + 1] = name_in_link_target end end
			for index = #names_in_link_target, 1, -1 do remaining_names[#remaining_names + 1] = names_in_link_target[index] end
			find_next_entry()
		end))
	end
	find_next_entry()
	return operation_sequence.operation
end

return M
