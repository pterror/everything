-- linux.trash, with a made-up folder in place of another disk.
local support = ...
local neighbors = require("pdog_tests.neighbors")
local results = require("results")
local utc = require("times.time_zones").utc
local eq = support.eq
local T = {}

local USER_ID = 1000

-- Runs set_up_shared_trash(disk_path) on a made-up disk, moves a file on that disk to the trash, and checks that it went into the
-- folder trash_directory_name at the top of the disk. has_sticky_bit: what the disk's ".Trash" is said to have.
local function expect_trashed_into(trash_directory_name, has_sticky_bit, set_up_shared_trash)
	local world = neighbors.new(support)
	local disk_folders = world.create_disk_folders_without_watching()
	world.finally(disk_folders.close)
	local home, disk = world.directory(), world.directory()
	set_up_shared_trash(disk.path)
	-- The real file system, except that everything in the made-up disk is on a device of its own, which is listed as mounted there.
	local file_system = {}
	for name, operation in pairs(support.files) do file_system[name] = operation end
	file_system.status = function(path)
		local status = support.files.status(path)
		if status and (path == disk.path or path:sub(1, #disk.path + 1) == disk.path .. "/") then status.device_id = status.device_id + 1 end
		if status and path == disk.path .. "/.Trash" then status.has_sticky_bit = has_sticky_bit or nil end
		return status
	end
	file_system.read_file = function(path)
		if path == "/proc/self/mountinfo" then return "1 1 0:1 / " .. disk.path .. " rw - ext4 made-up rw\n" end
		return support.files.read_file(path)
	end
	local trash = require("linux.trash")({ get_folder = disk_folders.get_folder, files = file_system, home_path = home.path, data_path = home.path, user_id = USER_ID, time_zone = utc, now_unix_seconds = function() return 0 end })
	disk.write("letter.txt", "made-up content")
	local trashed_path = world.value(function(told)
		trash.move_path_to_trash(disk.path .. "/letter.txt", nil, function(path, why) told(results.success(path or why)) end)
	end)
	eq(trashed_path, disk.path .. "/" .. trash_directory_name .. "/files/letter.txt")
	local info = trash.find_trash_info(trashed_path)
	eq(info and info.origin, disk.path .. "/letter.txt")
	eq(support.files.find_file_type(disk.path .. "/.Trash-" .. USER_ID) ~= nil, trash_directory_name == ".Trash-" .. USER_ID, "whether .Trash-$uid was made")
	world.close()
end

local function make_directory(path) assert(support.files.create_directory(path)) end

function T.an_existing_folder_of_the_user_in_the_shared_trash_is_used()
	expect_trashed_into(".Trash/" .. USER_ID, true, function(disk_path)
		make_directory(disk_path .. "/.Trash")
		make_directory(disk_path .. "/.Trash/" .. USER_ID)
	end)
end

function T.the_folder_of_the_user_is_made_in_the_shared_trash()
	expect_trashed_into(".Trash/" .. USER_ID, true, function(disk_path) make_directory(disk_path .. "/.Trash") end)
end

function T.a_shared_trash_without_the_sticky_bit_is_not_used()
	expect_trashed_into(".Trash-" .. USER_ID, false, function(disk_path) make_directory(disk_path .. "/.Trash") end)
end

function T.a_link_as_the_shared_trash_is_not_used()
	expect_trashed_into(".Trash-" .. USER_ID, true, function(disk_path)
		make_directory(disk_path .. "/elsewhere")
		assert(support.files.create_link("elsewhere", disk_path .. "/.Trash"))
	end)
end

function T.a_link_as_the_folder_of_the_user_is_not_used()
	expect_trashed_into(".Trash-" .. USER_ID, true, function(disk_path)
		make_directory(disk_path .. "/.Trash")
		make_directory(disk_path .. "/elsewhere")
		assert(support.files.create_link("../elsewhere", disk_path .. "/.Trash/" .. USER_ID))
	end)
end

return T
