-- Translates between the paths of shared files on this computer and their addresses in the web page.
local resources = require("pdog.resource")
--: local reaching = require("pdog.resource_client")

local M = {}

-- only_file_name: this file of the folder is shared, and nothing else of it. nil: all that is in the folder, and the folder itself.
--: SharedAddressTranslationDependencies = { address_resource_client = reaching.ResourceClient, shared_folder_path = String, address_of_shared_folder = String, only_file_name = Optional(String) }
--: is_data_type(SharedAddressTranslationDependencies)
-- Each returns nil for what isn't shared. Whether the file exists isn't checked.
--: SharedAddressTranslation = { find_address_of_path = Function({ String }, { Optional(String) }), find_path_of_address = Function({ String }, { Optional(String) }) }
--: is_data_type(SharedAddressTranslation)

function M.create_shared_address_translation(dependencies)
	--: is(dependencies, SharedAddressTranslationDependencies)
	--: returns(SharedAddressTranslation)
	local only_file_name, shared_folder_address = dependencies.only_file_name, dependencies.address_of_shared_folder
	local path_prefix = dependencies.shared_folder_path == "/" and "/" or dependencies.shared_folder_path .. "/"
	local function is_shared(names)
		--: is(names, List(String))
		--: returns(Boolean)
		return not only_file_name or #names == 1 and names[1] == only_file_name
	end
	return { find_address_of_path = function(path)
		local names, address = {}, shared_folder_address --: is(names, List(String))
		if path ~= dependencies.shared_folder_path then
			if path:sub(1, #path_prefix) ~= path_prefix then return nil end
			for name in path:sub(#path_prefix + 1):gmatch("[^/]+") do
				names[#names + 1] = name
				address = resources.in_folder(dependencies.address_resource_client, address, name)
			end
		end
		return is_shared(names) and address or nil
	end, find_path_of_address = function(address)
		local names, rest = {}, address --: is(names, List(String))
		while rest ~= shared_folder_address do
			local folder_address, name = resources.split_entry_address(rest)
			-- Names come from the other device.
			if not folder_address or not name or name == "" or name == "." or name == ".." or name:find("[/%z]") then return nil end
			table.insert(names, 1, name)
			rest = folder_address
		end
		if not is_shared(names) then return nil end
		return #names == 0 and dependencies.shared_folder_path or path_prefix .. table.concat(names, "/")
	end }
end

return M
