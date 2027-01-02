-- The token from the program that started this one, which allows its window to come to the front.
local M = {}

-- Returns nil if there is none. Wayland calls it an activation token, and X11 a startup id, which Wayland compositors don't accept.
function M.find_launch_token(getenv)
	--: is(getenv, Function({ String }, { Optional(String) }))
	--: returns(Optional(String))
	local token = getenv("XDG_ACTIVATION_TOKEN") or ""
	if token == "" and (getenv("WAYLAND_DISPLAY") or "") == "" then token = getenv("DESKTOP_STARTUP_ID") or "" end
	return token ~= "" and token or nil
end

return M
