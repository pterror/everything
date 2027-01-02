-- The permission bits of a Unix file mode.
local M = {}

-- Returns the mode with the execute permissions of a program or of another file: a program gets one for each of owner, group and others
-- that may read it, and another file none. The bits above the nine permissions are kept.
function M.get_unix_mode_with_execute_permissions(mode, is_program)
	--: is(mode, Number); is(is_program, Boolean)
	--: returns(Number)
	local new_mode = mode - mode % 512
	for _, permission_shift in ipairs({ 64, 8, 1 }) do
		local permissions = math.floor(mode / permission_shift) % 8
		new_mode = new_mode + permission_shift * (permissions - permissions % 2 + (is_program and permissions >= 4 and 1 or 0))
	end
	return new_mode
end

return M
