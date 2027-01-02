-- What a folder can't be dropped on (pdog.dragged_items, pdog.find_item_containing_folder, pdog.item_locations).
local support = ...
local resource_addresses = require("web.resource_addresses")
local create_find_item_containing_folder = require("pdog.find_item_containing_folder")
local create_item_locations = require("pdog.item_locations")
local dragged_items = require("pdog.dragged_items")
local disk_addresses = require("pdog_tests.data_only_disk_addresses")
local eq = support.eq
local T = {}

local client = { create_read_result_address = resource_addresses.create_read_result_address, create_sibling_address = resource_addresses.create_sibling_address }
local function get_address(path) return disk_addresses.entry_address_from_path(client, path) end
local function create_item(address) return { address = address, name = address:match("([^/]*)$") } end

-- "/home/link" leads to "/home/box", and "server/link" to "server/box".
local function create_finder(large_selection)
	local function find_path_without_links(path)
		return (path == "/home/link" or path:sub(1, 11) == "/home/link/") and "/home/box" .. path:sub(11) or path
	end
	return create_find_item_containing_folder(create_item_locations(disk_addresses, find_path_without_links, function(address_text)
		return (address_text:gsub("/home/link$", "/home/box"))
	end), function() return large_selection end)
end

function T.a_folder_contains_itself_and_what_is_inside_it()
	local find_item_containing_folder = create_finder(nil)
	local box, other = create_item(get_address("/home/box")), create_item(get_address("/home/other"))
	for path, name in pairs({ ["/home/box"] = "box", ["/home/box/inner"] = "box", ["/home/link"] = "box", ["/home/link/inner"] = "box", ["/home/box 2"] = false, ["/home"] = false, ["/home/other/box"] = "other" }) do
		eq(find_item_containing_folder({ other, box }, get_address(path)) or false, name, path)
	end
	-- Only the link itself would be put into the folder.
	eq(find_item_containing_folder({ create_item(get_address("/home/link")) }, get_address("/home/box")), nil)
	eq(find_item_containing_folder({ create_item(get_address("/home/link/inner")) }, get_address("/home/box/inner")), "inner")
end

function T.a_folder_on_a_server_contains_what_is_inside_it()
	local find_item_containing_folder = create_finder(nil)
	local home = disk_addresses.place_at(client, "sftp://server/home")
	local function in_folder(folder_address, name) return client.create_sibling_address(client.create_read_result_address(folder_address, "list", nil) .. "/", name) end
	local box = create_item(in_folder(home, "box"))
	eq(find_item_containing_folder({ box }, in_folder(in_folder(home, "box"), "inner")), "box")
	eq(find_item_containing_folder({ box }, disk_addresses.place_at(client, "sftp://server/home/box/inner")), "box")
	eq(find_item_containing_folder({ box }, disk_addresses.place_at(client, "sftp://server/home/link")), "box")
	eq(find_item_containing_folder({ box }, disk_addresses.place_at(client, "sftp://other/home/box")), nil)
	eq(find_item_containing_folder({ box }, get_address("/home/box")), nil)
end

function T.a_large_selection_can_contain_the_folder()
	local names = { "file", "box" }
	local find_item_containing_folder = create_finder({ count = #names, is_folder = function(i) return names[i] == "box" end, at = function(i) return get_address("/home/" .. names[i]) end, name = function(i) return names[i] end })
	eq(find_item_containing_folder({}, get_address("/home/box/inner")), "box")
	eq(find_item_containing_folder({}, get_address("/home/file/inner")), nil)
end

function T.what_another_program_drags_is_read_once()
	local read_count, finish_reading = 0, nil
	local data_offer = { media_types = { paths = true }, read_with_limit = function(_, _, callback) read_count, finish_reading = read_count + 1, callback end }
	local items = dragged_items.create_dragged_items({ find_item_containing_folder = create_finder(nil), item_list_formats = { { item_list_media_type = "paths", read_item_addresses = function(text) return { get_address(text) } end } } })
	local is_refused = nil
	eq(items.would_put_folder_into_itself(data_offer, get_address("/home/box")), false, "not known yet")
	items.check_whether_drop_puts_folder_into_itself(data_offer, get_address("/home/box"), function(is_refused_now) is_refused = is_refused_now end)
	eq(is_refused, nil)
	finish_reading("/home/box")
	eq(is_refused, true)
	eq(items.would_put_folder_into_itself(data_offer, get_address("/home/box")), true)
	eq(items.would_put_folder_into_itself(data_offer, get_address("/home")), false)
	eq(read_count, 1)
	items.set_items_dragged_from_this_program({ create_item(get_address("/home/other")) })
	eq(items.would_put_folder_into_itself({ media_types = {} }, get_address("/home/other")), true)
	items.set_items_dragged_from_this_program(nil)
	eq(items.would_put_folder_into_itself({ media_types = {} }, get_address("/home/other")), false)
end

return T
