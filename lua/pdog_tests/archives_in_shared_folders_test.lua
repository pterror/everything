-- Archives that are opened as folders: by the app, and by another device in what is shared with it. A device is served by what the app is made of
-- (pdog.startup.sharing, pdog.web_page, web.resource_server); only the HTTP server between them is left out.
local codec = require("web.codec")
local disk_addresses = require("pdog_tests.data_only_disk_addresses")
local file_codec = require("files.file_codec")
local json = require("web.json")
local memory_file = require("files.memory_file")
local neighbors = require("pdog_tests.neighbors")
local resource_addresses = require("web.resource_addresses")
local resource_server = require("web.resource_server")
local results = require("results")
local sharings = require("pdog.sharing")
local sliced_computations = require("pdog.startup.sliced_computations")
local zlib_data = require("game_engine_files.zlib_data")
local support = ...
local eq = support.eq
local T = {}

local function word(value)
	return string.char(value % 256, math.floor(value / 256) % 256, math.floor(value / 65536) % 256, math.floor(value / 16777216) % 256)
end

-- An archive of Ren'Py (version 3.0, with the key 0) of these files, in this order: { { name, content }, ... }. After the index comes `end_of_file`.
local function renpy_archive(entries, end_of_file)
	local header_bytes = 34
	local contents, index, offset = {}, { "\128\2}" }, header_bytes
	for i, entry in ipairs(entries) do
		local name, content = entry[1], entry[2]
		index[#index + 1] = "X" .. word(#name) .. name .. "]J" .. word(offset) .. "J" .. word(#content) .. "\134as"
		contents[i], offset = content, offset + #content
	end
	index[#index + 1] = "."
	local compressed = zlib_data(support.memory).compress_zlib_data(table.concat(index), function() end)
	return ("RPA-3.0 %016x %08x\n"):format(offset, 0) .. table.concat(contents) .. compressed .. (end_of_file or "")
end

local function run_command(...)
	local is_success, printed = support.run(60, ...)
	assert(is_success, printed)
end

-- Every file, folder and link below a folder, as "type permissions-to-execute path", sorted.
local function list_tree(path)
	local is_success, printed = support.run(60, "sh", "-c", 'cd "$1" && find . -mindepth 1 \\( -type f -perm /111 -printf "executable %P\\n" \\) -o -printf "%y %P\\n" | LC_ALL=C sort', "sh", path)
	assert(is_success, printed)
	local lines = {} --: is(lines, List(String))
	for line in printed:gmatch("[^\n]+") do lines[#lines + 1] = line end
	return table.concat(lines, ", ")
end

local function formats_of_app(world)
	return require("pdog.startup.archive_readers")(world.tools, world.tools.now_unix_seconds, world.memory, nil)
end

-- The sharing of the app. grants: by device, what it was given (pdog.sharing). Returns connect(device) -> what the device can ask of the computer.
local function share_as_the_app_does(world, disk, grants)
	local settings_without_values = { fields = function() return {} end, follow = function() return function() end end, change = function() end }
	local program_folder = world.directory()
	local function nothing() end
	local function none() return {} end
	local site = nil
	local files = setmetatable({ read_file = function(path)
		-- The page's program, which isn't built for this.
		if path:find("/page%-%x+%.js$") then return "" end
		return support.files.read_file(path)
	end }, { __index = support.files })
	local web_server = { host_site = function(_, options)
		site = options
		return { port = 1, error_messages = {}, stop = nothing, device_registry = { find_granted_access = function(_, device) return grants[device] end, is_connection_private = function() return true end } }
	end }
	local tools = world.tools
	local options = { character_names = nothing, log = nothing, state = program_folder.path, source = support.root, home = world.home, saving = { read = nothing, replace = nothing },
		settings = { follow = nothing, fields = none }, settings_for_everything = settings_without_values, list_settings_documents_of_computer = function() return {} end, device_settings = { get_settings_of_device = function() return settings_without_values end, get_settings_of_this_device = function() return settings_without_values end }, look = { get_theme = none }, reach = resource_addresses, types = {}, disk = disk, trash = {}, models = {},
		ways = { metadata = { property_reader = {} }, cropping = {}, pixels_of = nothing, peaks_of = nothing, spectrograms = {} },
		coloring = { colorer = {}, outliner = {} }, schemas = {}, sources = { readings = none, notes = none }, notebook_folders = none, index_of = nothing,
		browser_origin_ports = { claim_port = nothing }, container_formats = formats_of_app(world) }
	local serve = require("pdog.startup.sharing")(options, files, support.memory, tools, tools.now_unix_seconds, tools.random_bytes, function() return program_folder.path end,
		nothing, nothing, {}, nothing, web_server, none, function() return true end).serve
	local settings = { is_on = true, listen = {}, port = 1, addresses = {}, changes_without_encryption = false, keeps_versions = false }
	assert(serve(settings, {}, {}, nothing))

	return function(device)
		local root_writers = assert(site.get_root_writers(device))
		local change_count = 0
		local server = resource_server.new({ file_byte_range_codec = file_codec.Range(codec.DATA_ONLY_ENDPOINT), file_json_codec = file_codec.File(codec.DATA_ONLY_ENDPOINT), root_writers = root_writers,
			-- A request that is refused for what it names is logged. The tests look at the responses.
			log = nothing,
			create_change_key = not site.is_device_read_only(device) and function()
				change_count = change_count + 1
				return ("%x"):format(change_count)
			end or nil })
		local function wait(start)
			local response = nil
			start(function(one) response = one end)
			world.run(function() return response ~= nil end)
			return response
		end
		local connection = { root_names = root_writers }
		-- The response of a method that reads, such as list; "" for the object itself.
		function connection.read(address, method_name)
			return wait(function(told) server:handle_get(address, method_name, "", told) end)
		end
		function connection.change(address, method_name, argument)
			return wait(function(told) server:handle_post("f" .. tostring(change_count), address, method_name, argument and assert(json.parse_surrogateescape(argument)), told) end)
		end
		function connection.content(address)
			local opened = wait(function(told) server:open_content(address, told) end)
			if opened.discriminator ~= "done" then return nil, opened.error_message end
			local read = wait(function(told) opened.value.read_byte_range(0, 1e6, told) end)
			if read.discriminator ~= "done" then return nil, read.error_message end
			return read.value
		end
		function connection.copy(from_folder_address, name, to_folder_address, to_name)
			return connection.change("files", "copy", ('{"folder":{"at":%s},"name":%s,"entity_tag":"","to":{"at":%s},"to_name":%s}'):format(json.serialize_text(from_folder_address), json.serialize_text(name), json.serialize_text(to_folder_address), json.serialize_text(to_name)))
		end
		return connection
	end
end

-- The address under which a device has the folder in an archive. path: below what is shared. within: paths of nested archives.
local function archive_folder_address(path, ...)
	local within = {}
	for i, one in ipairs({ ... }) do within[i] = json.serialize_text(one) end
	local argument = ('{"path":%s,"within":[%s]}'):format(json.serialize_text(path), table.concat(within, ","))
	return resource_addresses.create_read_result_address("open", "open_inside", assert(json.parse_surrogateescape(argument)))
end

local function with_world(check)
	local world = neighbors.new(support)
	local disk = world.create_disk_folders_without_watching()
	local is_success, error_message = xpcall(function() check(world, disk) end, support.traceback)
	disk.close()
	world.close()
	if not is_success then error(error_message, 0) end
end

local function assert_listed(connection, address, name)
	local response = connection.read(address, "list")
	assert(response.status == 200 and response.body:find(json.serialize_text(name), 1, true), address .. ": " .. response.status .. " " .. response.body)
end

local function assert_refused(connection, address, secret)
	local response = connection.read(address, "list")
	assert(response.status ~= 200 or not response.body:find(secret, 1, true), address .. " lists " .. response.body)
	assert(response.status ~= 200, address .. " is opened: " .. response.body)
end

-- "outside" has what no device may get; "shared" and "other" are shared.
local function create_folders(world)
	local folder = world.directory()
	for _, name in ipairs({ "outside", "shared", "shared/sub", "other" }) do run_command("mkdir", folder.path .. "/" .. name) end
	local secret_archive = renpy_archive({ { "hidden/secret_name.txt", "the secret" } })
	folder.write("outside/secret.rpa", secret_archive)
	folder.write("shared/game.rpa", renpy_archive({ { "images/picture.txt", "shared picture" }, { "script.rpy", "label start:" } }))
	folder.write("shared/sub/deeper.rpa", renpy_archive({ { "a/b.txt", "shared b" } }))
	folder.write("other/other.rpa", renpy_archive({ { "private/of_other_device.txt", "another device's" } }))
	return folder
end

T["a device opens archives in what is shared with it, and nothing outside by path or by a link on the disk"] = function()
	with_world(function(world, disk)
		local folder = create_folders(world)
		for link_name, target in pairs({ relative_folder_link = "../outside", absolute_folder_link = folder.path .. "/outside", ["relative_link.rpa"] = "../outside/secret.rpa", ["absolute_link.rpa"] = folder.path .. "/outside/secret.rpa",
			["sub/parent_link"] = "../.." }) do run_command("ln", "-s", target, folder.path .. "/shared/" .. link_name) end
		local connection = share_as_the_app_does(world, disk, { reader = sharings.serialize_share_grant(folder.path .. "/shared", false, false) })("reader")
		assert_listed(connection, archive_folder_address("/game.rpa"), "script.rpy")
		assert_listed(connection, archive_folder_address("/sub/deeper.rpa"), "a")
		eq(connection.content(archive_folder_address("/game.rpa") .. "/list/script.rpy/file"), "label start:")
		for _, path in ipairs({ "/../outside/secret.rpa", "/sub/../../outside/secret.rpa", "/./../outside/secret.rpa", folder.path .. "/outside/secret.rpa", "~/../outside/secret.rpa", "/relative_folder_link/secret.rpa", "/absolute_folder_link/secret.rpa",
			"/relative_link.rpa", "/absolute_link.rpa", "/sub/parent_link/outside/secret.rpa" }) do
			assert_refused(connection, archive_folder_address(path), "hidden")
			eq(connection.content(archive_folder_address(path) .. "/list/hidden/list/secret_name.txt/file"), nil, path)
		end
		-- A folder is not opened by its path either.
		local outside_by_path = assert(json.parse_surrogateescape('{"path":' .. json.serialize_text(folder.path .. "/outside") .. "}"))
		assert_refused(connection, resource_addresses.create_read_result_address("open", "open_folder", outside_by_path), "secret")
	end)
end

T["a device that was given one file opens no other"] = function()
	with_world(function(world, disk)
		local folder = create_folders(world)
		folder.write("shared/neighbor.rpa", renpy_archive({ { "hidden/secret_name.txt", "the secret" } }))
		local connection = share_as_the_app_does(world, disk, { reader = sharings.serialize_share_grant(folder.path .. "/shared/game.rpa", false, false) })("reader")
		assert_listed(connection, archive_folder_address("/game.rpa"), "script.rpy")
		assert_refused(connection, archive_folder_address("/neighbor.rpa"), "hidden")
		assert_refused(connection, archive_folder_address("/sub/deeper.rpa"), "a")
	end)
end

T["a device copies nothing with the folder of another device, or with one it made up"] = function()
	with_world(function(world, disk)
		local folder = create_folders(world)
		local connect = share_as_the_app_does(world, disk, { first = sharings.serialize_share_grant(folder.path .. "/other", true, false), second = sharings.serialize_share_grant(folder.path .. "/shared", true, false) })
		local first, second = connect("first"), connect("second")
		local folder_of_first = archive_folder_address("/other.rpa")
		assert_listed(first, folder_of_first, "private")
		-- With the address of the folder itself, and with the one of its object, which ends with a hash of it.
		local object = assert(json.parse_surrogateescape(first.read(folder_of_first .. "/list/private", "").body))
		local object_address = object.fields.value.fields.at
		for _, address in ipairs({ folder_of_first, object_address, folder.path .. "/other", "shared/../../other" }) do
			assert(second.copy(address, "private", "shared", "taken").status ~= 200, address)
			assert(second.copy(address, "other.rpa", "shared", "taken").status ~= 200, address)
		end
		local made_up = ('{"folder":{"at":"x","can":["find_entry_by_name","list"]},"name":"private","entity_tag":"","to":{"at":"shared"},"to_name":"taken"}')
		assert(second.change("files", "copy", made_up).status ~= 200)
		eq(list_tree(folder.path .. "/shared"), "d sub, f game.rpa, f sub/deeper.rpa")
		-- What the second one can reach itself is copied.
		eq(second.copy(archive_folder_address("/game.rpa"), "images", "shared", "taken").status, 200)
		eq(list_tree(folder.path .. "/shared"), "d sub, d taken, f game.rpa, f sub/deeper.rpa, f taken/picture.txt")
		-- And not to a folder of the first.
		assert(second.copy(archive_folder_address("/game.rpa"), "images", folder_of_first, "put").status ~= 200)
		eq(list_tree(folder.path .. "/other"), "f other.rpa")
	end)
end

T["names and links in an archive lead nowhere outside, and a copy makes no link and no executable file"] = function()
	with_world(function(world, disk)
		local folder = create_folders(world)
		folder.write("shared/names.rpa", renpy_archive({ { "ok/inside.txt", "fine" }, { "../escaped_by_parent", "x" }, { "/" .. folder.path .. "/outside/escaped_by_root", "x" }, { "ok/../../escaped_by_detour", "x" } }))
		local packed = folder.path .. "/packed"
		run_command("mkdir", "-p", packed .. "/d")
		folder.write("packed/d/program", "#!/bin/sh\n")
		run_command("chmod", "755", packed .. "/d/program")
		for link_name, target in pairs({ inside_link = "program", relative_outside = "../../../outside", absolute_outside = folder.path .. "/outside" }) do run_command("ln", "-s", target, packed .. "/d/" .. link_name) end
		run_command("tar", "-C", packed, "-cf", folder.path .. "/shared/links.tar", "d")
		local connection = share_as_the_app_does(world, disk, { writer = sharings.serialize_share_grant(folder.path .. "/shared", true, false) })("writer")
		for _, link_name in ipairs({ "relative_outside", "absolute_outside" }) do
			local through_link = archive_folder_address("/links.tar") .. "/list/d/list/" .. link_name
			assert_refused(connection, through_link, "secret.rpa")
			eq(connection.content(through_link .. "/list/secret.rpa/file"), nil)
			assert_refused(connection, archive_folder_address("/links.tar", "d/" .. link_name .. "/secret.rpa"), "hidden")
			assert(connection.copy(through_link, "secret.rpa", "shared", "through_" .. link_name).status ~= 200)
		end
		eq(connection.copy(archive_folder_address("/links.tar"), "d", "shared", "from_tar").status, 200)
		eq(connection.copy(archive_folder_address("/links.tar") .. "/list/d", "program", "shared", "program_alone").status, 200)
		eq(connection.copy(archive_folder_address("/names.rpa"), "ok", "shared", "from_names").status, 200)
		for _, name in ipairs({ "..", "escaped_by_parent", "a/../../b" }) do assert(connection.copy(archive_folder_address("/names.rpa"), name, "shared", "bad").status ~= 200, name) end
		assert(connection.copy(archive_folder_address("/names.rpa"), "ok", "shared", "../escaped_by_target_name").status ~= 200)
		eq(list_tree(folder.path .. "/shared"), "d from_names, d from_tar, d sub, f from_names/inside.txt, f from_tar/program, f game.rpa, f links.tar, f names.rpa, f program_alone, f sub/deeper.rpa")
		eq(list_tree(folder.path .. "/outside"), "f secret.rpa")
		eq(support.files.find_file_type(folder.path .. "/escaped_by_parent"), nil)
		eq(support.files.find_file_type(folder.path .. "/escaped_by_detour"), nil)
	end)
end

T["a device that can only read writes nothing"] = function()
	with_world(function(world, disk)
		local folder = create_folders(world)
		local before = list_tree(folder.path .. "/shared")
		local connection = share_as_the_app_does(world, disk, { reader = sharings.serialize_share_grant(folder.path .. "/shared", false, false) })("reader")
		eq(connection.root_names.files, nil)
		eq(connection.root_names.removed, nil)
		eq(connection.root_names.edits, nil)
		local reading = { find_entry_by_name = true, list = true, subscribe_to_changes = true, read = true, read_part = true, list_properties = true, list_conversion_data_losses = true, open_folder = true, open_inside = true, open_place = true }
		for _, address in ipairs({ "shared", "open", archive_folder_address("/game.rpa"), archive_folder_address("/game.rpa") .. "/list/images", archive_folder_address("/game.rpa") .. "/list/script.rpy/file", "shared/list/game.rpa/file" }) do
			local response = connection.read(address, "")
			eq(response.status, 200, address .. " " .. response.body)
			local object = assert(json.parse_surrogateescape(response.body))
			for _, method_name in ipairs(object.fields.value.fields.can.items) do assert(reading[method_name], address .. " can " .. method_name) end
		end
		assert(connection.change("shared", "add_folder", '"made"').status ~= 200)
		assert(connection.copy(archive_folder_address("/game.rpa"), "images", "shared", "made").status ~= 200)
		eq(list_tree(folder.path .. "/shared"), before)
	end)
end

-- What the app opens archives with.
local function open_in_app(world, disk, path)
	local opener = require("pdog.local_opener")({ at = disk.get_folder, kind = support.files.find_file_type, home = world.home, tools = world.tools, place = function() error("no other computer") end, formats = formats_of_app(world) })
	return world.ask(function(told) opener.open_inside({ path = path, within = {} }, told) end)
end

local function names_in(world, opened)
	eq(opened.discriminator, "done", opened.error_message)
	local names = {} --: is(names, List(String))
	for i, entry in ipairs(world.value(opened.value.list).items) do names[i] = entry.name end
	table.sort(names)
	return table.concat(names, " ")
end

T["the app opens an archive of Ren'Py as a folder, also one that ends with a ZIP, and says why a damaged one isn't opened"] = function()
	with_world(function(world, disk)
		local folder = world.directory()
		folder.write("zipped_source", "in the zip")
		-- A ZIP with one file, stored without compression.
		local name, content = "only_in_zip.txt", "zip"
		local function half(value) return string.char(value % 256, math.floor(value / 256)) end
		local sizes = word(0x2aa8d9c9) .. word(#content) .. word(#content) .. half(#name) .. half(0)
		local entry = "PK\3\4" .. half(20) .. half(0) .. half(0) .. word(0) .. sizes .. name .. content
		local directory = "PK\1\2" .. half(20) .. half(20) .. half(0) .. half(0) .. word(0) .. sizes .. half(0) .. half(0) .. half(0) .. word(0) .. word(0) .. name
		local zip = entry .. directory .. "PK\5\6" .. word(0) .. half(1) .. half(1) .. word(#directory) .. word(#entry) .. half(0)
		folder.write("zip_alone.zip", zip)
		eq(names_in(world, open_in_app(world, disk, folder.path .. "/zip_alone.zip")), name)
		folder.write("ends_with_zip.rpa", renpy_archive({ { "images/picture.txt", "p" }, { "script.rpy", "label start:" } }, zip))
		eq(names_in(world, open_in_app(world, disk, folder.path .. "/ends_with_zip.rpa")), "images script.rpy")
		folder.write("damaged.rpa", "RPA-3.0 0000000000000022 00000000\nthis is no compressed index")
		local damaged = open_in_app(world, disk, folder.path .. "/damaged.rpa")
		eq(damaged.discriminator, "failed")
		assert(damaged.error_message:find("damaged.rpa", 1, true), damaged.error_message)
		-- The view of a file goes by what it begins with, and this beginning is also that of a text.
		local text_files = require("pdog.text_files")
		eq((text_files.recognized("RPA-3.0 0000000000000022 00000000\nmade of text")), nil)
		assert(text_files.recognized("RPA is a text\n"), "other texts stay texts")
	end)
end

return T
