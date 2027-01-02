-- Converts between addresses and paths on disk, for things that were reached through pdog.resource_opener.
--
--   disk.create_disk_addresses(disk_address_json_codecs) -> DiskAddresses, which has:
--   disk.at_of(reach, path) -> the address for an absolute path, as an entry of its parent folder, so that it can be renamed and moved
--   disk.folder_at(reach, path) -> the address of the folder itself, as a target for adding things
--   disk.path_of(at) -> the path, or nil if it isn't on the disk
--   disk.archive_folder_address_from_path(reach, path, within) -> the address of what a file on the disk contains, as a folder (pdog.resource_opener, open_inside)
--   disk.inside_at_of(reach, at) -> the address of what the file at this address contains, whether the file is on the disk or in an archive itself; nil: it's neither
--   disk.inside_of(at) -> where a thing in such a folder is: path, within, and names: those that lead to it from the top of the innermost archive; none for the folder itself. nil: it isn't in one
--   disk.place_at(reach, address) -> the address of a folder on another machine (pdog.resource_opener, open_place). address: as folders.remote_address writes it
--   disk.place_of(at) -> where a thing on another machine is: address: of the folder that was opened, and names: those that lead to the thing from there. nil: it isn't on one
local percent = require("web.percent_encoding")
local json = require("web.json")
local reaching = require("pdog.resource_client")
local thing = require("pdog.resource")
--: local codec = require("web.codec")
--: local resource_opener = require("pdog.resource_opener")

local M = {}

--: Inside = { path = String, within = List(String), names = List(String) }
--: Place = { address = String, names = List(String) }
-- The codecs of the parameters in the addresses, which pdog.resource_opener declares.
--: DiskAddressJsonCodecs = { folder_to_open_json_codec = codec.JsonCodec(resource_opener.Where), archive_to_open_json_codec = codec.JsonCodec(resource_opener.Inside), remote_place_to_open_json_codec = codec.JsonCodec(resource_opener.Place) }
--: DiskAddressJsonCodecsNeed = { disk_address_json_codecs = DiskAddressJsonCodecs }
--: is_data_type(DiskAddressJsonCodecsNeed)
--: DiskAddresses = {
--:   folder_address_from_path = Function({ reaching.ResourceClient, String }, { String }),
--:   entry_address_from_path = Function({ reaching.ResourceClient, String }, { String }),
--:   archive_folder_address_from_path = Function({ reaching.ResourceClient, String, List(String) }, { String }),
--:   inside_of = Function({ String }, { Optional(Inside) }),
--:   place_at = Function({ reaching.ResourceClient, String }, { String }),
--:   remote_location_from_address = Function({ String }, { Optional(Place) }),
--:   inside_at_of = Function({ reaching.ResourceClient, String }, { Optional(String) }),
--:   path_from_address = Function({ String }, { Optional(String) }),
--: }
--: DiskPathFromAddressNeed = { path_from_address = Function({ String }, { Optional(String) }) }
--: extends(DiskAddresses, DiskPathFromAddressNeed)
--: is_data_type(DiskPathFromAddressNeed)
--: DiskAddressesNeed = { disk_addresses = DiskAddresses }
--: is_data_type(DiskAddressesNeed)

function M.create_disk_addresses(disk_address_json_codecs)
	--: is(disk_address_json_codecs, DiskAddressJsonCodecs)
	--: returns(DiskAddresses)

	local function folder_address_from_path(reach, path)
		--: is(reach, reaching.ResourceClient)
		--: is(path, String)
		--: returns(String)
		return reach.create_read_result_address("open", "open_folder", disk_address_json_codecs.folder_to_open_json_codec.write({ path = path }, ""))
	end

	local function entry_address_from_path(reach, path)
		--: is(reach, reaching.ResourceClient)
		--: is(path, String)
		--: returns(String)
		local place, name = path:match("^(.*)/([^/]+)/*$")
		if not place or not name then return folder_address_from_path(reach, path) end
		return thing.in_folder(reach, folder_address_from_path(reach, place == "" and "/" or place), name)
	end

	-- The names in what follows the opening part of an address, `/list/<name>/list/<name>`; nil if it has another form.
	local function names_from_address_steps(steps)
		--: is(steps, String)
		--: returns(Optional(List(String)))
		local names = {} --: is(names, List(String))
		while steps ~= "" do
			local name, more = steps:match("^/list/([^/]+)(.*)$")
			if not name or not more then return nil end
			names[#names + 1], steps = percent.decode(name), more
		end
		return names
	end

	local function path_of(at)
		--: is(at, String)
		--: returns(Optional(String))
		local opened, rest = at:match("^open/open_folder=([^/#]*)([^#]*)")
		if not opened or not rest then return nil end
		local given = json.parse_surrogateescape(percent.decode(opened))
		local worked, path = pcall(function() return disk_address_json_codecs.folder_to_open_json_codec.read(given).path end)
		if not worked or not path then return nil end
		if path == "/" then path = "" end
		local names = names_from_address_steps(rest)
		if not names then return nil end
		local whole_path = path .. (#names > 0 and "/" .. table.concat(names, "/") or "")
		return whole_path == "" and "/" or whole_path
	end
	local function archive_folder_address_from_path(reach, path, within)
		--: is(reach, reaching.ResourceClient); is(path, String); is(within, List(String))
		--: returns(String)
		return reach.create_read_result_address("open", "open_inside", disk_address_json_codecs.archive_to_open_json_codec.write({ path = path, within = within }, ""))
	end

	local function inside_of(at)
		--: is(at, String)
		--: returns(Optional(Inside))
		local opened, rest = at:match("^open/open_inside=([^/#]*)([^#]*)")
		if not opened or not rest then return nil end
		local given = json.parse_surrogateescape(percent.decode(opened))
		local within = {} --: is(within, List(String))
		local worked, path = pcall(function()
			local opened_archive = disk_address_json_codecs.archive_to_open_json_codec.read(given)
			within = opened_archive.within
			return opened_archive.path
		end)
		if not worked or not path then return nil end
		local names = names_from_address_steps(rest)
		if not names then return nil end
		return { path = path, within = within, names = names }
	end

	local function place_at(reach, address)
		--: is(reach, reaching.ResourceClient); is(address, String)
		--: returns(String)
		return reach.create_read_result_address("open", "open_place", disk_address_json_codecs.remote_place_to_open_json_codec.write({ address = address }, ""))
	end

	local function remote_location_from_address(at)
		--: is(at, String)
		--: returns(Optional(Place))
		local opened, rest = at:match("^open/open_place=([^/#]*)([^#]*)")
		if not opened or not rest then return nil end
		local given = json.parse_surrogateescape(percent.decode(opened))
		local worked, address = pcall(function() return disk_address_json_codecs.remote_place_to_open_json_codec.read(given).address end)
		if not worked or not address then return nil end
		local names = names_from_address_steps(rest)
		if not names then return nil end
		return { address = address, names = names }
	end

	-- A window asks this of each of its things whenever it shows itself, and reading the address costs: the last answers are kept. elsewhere: those that aren't on the disk.
	local known, elsewhere, count, MOST_KNOWN = {}, {}, 0, 2000 --: is(known, Map(String, String)); is(elsewhere, Set(String))
	local function path_from_address(at)
		--: is(at, String)
		--: returns(Optional(String))
		if elsewhere[at] then return nil end
		local path = known[at]
		if path then return path end
		if count >= MOST_KNOWN then known, elsewhere, count = {}, {}, 0 end
		path, count = path_of(at), count + 1
		if path then known[at] = path else elsewhere[at] = true end
		return path
	end

	local function inside_at_of(reach, at)
		--: is(reach, reaching.ResourceClient); is(at, String)
		--: returns(Optional(String))
		local path, inside = path_from_address(at), inside_of(at)
		if path then return archive_folder_address_from_path(reach, path, {}) end
		if not inside or #inside.names == 0 then return nil end
		local within = {} --: is(within, List(String))
		for i, one in ipairs(inside.within) do within[i] = one end
		within[#within + 1] = table.concat(inside.names, "/")
		return archive_folder_address_from_path(reach, inside.path, within)
	end

	local disk_addresses = { folder_address_from_path = folder_address_from_path, entry_address_from_path = entry_address_from_path, archive_folder_address_from_path = archive_folder_address_from_path, inside_of = inside_of, place_at = place_at, remote_location_from_address = remote_location_from_address, inside_at_of = inside_at_of, path_from_address = path_from_address } --: is(disk_addresses, DiskAddresses)
	return disk_addresses
end

-- The inside_at_of of a web page, whose addresses start at the shared folder rather than at a path on the disk. The computer opens an archive by its
-- path below the shared folder (pdog.startup.sharing), so a device can't name anything outside.
-- shared_folder_address: The address under which the device has that folder.
function M.create_shared_folder_archive_address_finder(disk_addresses, shared_folder_address)
	--: is(disk_addresses, DiskAddresses); is(shared_folder_address, String)
	--: returns(Function({ reaching.ResourceClient, String }, { Optional(String) }))
	return function(reach, file_address)
		if disk_addresses.inside_of(file_address) then return disk_addresses.inside_at_of(reach, file_address) end
		local names_below_shared_folder, folder_address = {}, file_address --: is(names_below_shared_folder, List(String))
		while folder_address ~= shared_folder_address do
			local parent_address, name = thing.split_entry_address(folder_address)
			if not parent_address or not name then return nil end
			table.insert(names_below_shared_folder, 1, name)
			folder_address = parent_address
		end
		if #names_below_shared_folder == 0 then return nil end
		return disk_addresses.archive_folder_address_from_path(reach, "/" .. table.concat(names_below_shared_folder, "/"), {})
	end
end

return M
