-- For a program that is started as root to get one privilege that its user lacks, and then becomes that user. A process whose user ids changed is not dumpable (prctl(2), PR_SET_DUMPABLE), so no program of that user can ever attach
-- to it, not even while it starts, which prctl() alone can't achieve for a program that was started as that user.
--
--   dropping_root_privileges.find_user_account(passwd_text, user_name) -> UserAccount, or nil. passwd_text: /etc/passwd
--   dropping_root_privileges.find_group_id(group_text, group_name) -> Number, or nil. group_text: /etc/group
--   dropping_root_privileges.drop_root_privileges(c, memory, user_account, supplementary_group_ids) -> true, or nil and an error message
local libc = require("c.libc")
local memories = require("bind.memory")

--: UserAccount = { account_user_id = Number, primary_group_id = Number }

local M = {}

function M.find_user_account(passwd_text, user_name)
	--: is(passwd_text, String); is(user_name, String)
	--: returns(Optional(UserAccount))
	for line in passwd_text:gmatch("[^\n]+") do
		local name, user_id, group_id = line:match("^([^:]*):[^:]*:(%d+):(%d+):")
		if name == user_name and user_id and group_id then return { account_user_id = tonumber(user_id) or 0, primary_group_id = tonumber(group_id) or 0 } end
	end
	return nil
end

function M.find_group_id(group_text, group_name)
	--: is(group_text, String); is(group_name, String)
	--: returns(Optional(Number))
	for line in group_text:gmatch("[^\n]+") do
		local name, group_id = line:match("^([^:]*):[^:]*:(%d+):")
		if name == group_name then return tonumber(group_id) end
	end
	return nil
end

function M.drop_root_privileges(c, memory, user_account, supplementary_group_ids)
	--: is(c, libc.Library); is(memory, memories.Memory); is(user_account, UserAccount); is(supplementary_group_ids, List(Number))
	--: returns(Optional(Boolean), Optional(String))
	if user_account.account_user_id == 0 then return nil, "the user is root" end
	local group_ids = memory.UInt32s(#supplementary_group_ids)
	for index, group_id in ipairs(supplementary_group_ids) do group_ids:set(index - 1, group_id) end
	local function describe(operation, errno)
		--: is(operation, String); is(errno, Optional(Number))
		--: returns(String)
		return operation .. ": " .. (errno and c.strerror(errno) or "unknown error")
	end
	local groups_result, groups_errno = c.setgroups(group_ids)
	if not groups_result then return nil, describe("setgroups", groups_errno) end
	-- The group first: afterwards it can't be changed anymore.
	local is_group_set, group_errno = c.setgid(user_account.primary_group_id)
	if not is_group_set then return nil, describe("setgid", group_errno) end
	local is_user_set, user_errno = c.setuid(user_account.account_user_id)
	if not is_user_set then return nil, describe("setuid", user_errno) end
	if c.getuid() ~= user_account.account_user_id or c.geteuid() ~= user_account.account_user_id then return nil, "the user id didn't change" end
	return true, nil
end

return M
