-- Whether only an administrator can change a file, which is what makes locked key sounds locked (docs/key_sounds.md).
--
--   files_only_root_can_change.find_why_others_can_change(c, memory, path) -> a sentence that names the part of the path that others can change, or nil if only root can
--
-- Every folder and symbolic link on the way counts, as whoever can rename one of them can put another file there. Each has to belong to root and must not be writable by others. Writable by
-- a group counts as by others, except with the sticky bit, which keeps members from renaming or removing what isn't theirs (/nix/store has it). An access control list that lets somebody else write shows as writable by the group.
local libc = require("c.libc")
local memories = require("bind.memory")


local FILE_TYPE_MASK, SYMBOLIC_LINK_TYPE = 0xF000, 0xA000
local OTHERS_MAY_WRITE_BIT, GROUP_MAY_WRITE_BIT, STICKY_BIT = 2, 16, 512
local MAX_SYMBOLIC_LINKS, MAX_LINK_BYTES = 40, 4096

local M = {}

local function has_bit(mode, bit_value)
	--: is(mode, Number); is(bit_value, Number)
	--: returns(Boolean)
	return math.floor(mode / bit_value) % 2 == 1
end

function M.find_why_others_can_change(c, memory, path)
	--: is(c, libc.Library); is(memory, memories.Memory); is(path, String)
	--: returns(Optional(String))
	if path:sub(1, 1) ~= "/" then return path .. " isn't an absolute path" end
	local remaining_names = {} --: is(remaining_names, List(String))
	local function put_in_front(relative_path)
		--: is(relative_path, String)
		--: returns()
		local position = 1
		for name in relative_path:gmatch("[^/]+") do
			table.insert(remaining_names, position, name)
			position = position + 1
		end
	end
	put_in_front(path)
	local reached_names, followed_link_count = {}, 0 --: is(reached_names, List(String)); is(followed_link_count, Number)
	local status = c.new.stat(1)
	local function find_why_not(checked_path)
		--: is(checked_path, String)
		--: returns(Optional(String), Number)
		if not c.lstat(checked_path, status) then return "can't read file information of " .. checked_path, 0 end
		local mode = status:get_st_mode(0)
		if status:get_st_uid(0) ~= 0 then return checked_path .. " doesn't belong to root", mode end
		-- A symbolic link's permissions mean nothing.
		if mode - mode % 4096 == SYMBOLIC_LINK_TYPE then return nil, mode end
		if has_bit(mode, OTHERS_MAY_WRITE_BIT) and not has_bit(mode, STICKY_BIT) then return checked_path .. " is writable by everyone", mode end
		if has_bit(mode, GROUP_MAY_WRITE_BIT) and not has_bit(mode, STICKY_BIT) then return checked_path .. " is writable by its group", mode end
		return nil, mode
	end
	local why_not = find_why_not("/")
	if why_not then return why_not end
	while #remaining_names > 0 do
		local name = table.remove(remaining_names, 1) or ""
		if name == ".." then
			reached_names[#reached_names] = nil
		elseif name ~= "." then
			reached_names[#reached_names + 1] = name
			local reached_path = "/" .. table.concat(reached_names, "/")
			local why, mode = find_why_not(reached_path)
			if why then return why end
			if mode - mode % 4096 == SYMBOLIC_LINK_TYPE then
				followed_link_count = followed_link_count + 1
				local target_bytes = memory.Bytes(MAX_LINK_BYTES)
				local length = c.readlink(reached_path, target_bytes)
				if followed_link_count > MAX_SYMBOLIC_LINKS or not length or length >= MAX_LINK_BYTES then return "can't follow the link " .. reached_path end
				local target = target_bytes:text(0, length)
				reached_names[#reached_names] = nil
				if target:sub(1, 1) == "/" then reached_names = {} end
				put_in_front(target)
			end
		end
	end
	return nil
end

return M
