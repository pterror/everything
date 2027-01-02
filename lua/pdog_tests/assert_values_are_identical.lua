-- assert_values_are_identical(got, want, what): an error at the caller unless got == want. what: put before the message.
-- A module of its own, as `support.eq` is declared for strings, numbers and booleans only.
local function assert_values_are_identical(got, want, what)
	--: is(what, Optional(String))
	--: returns()
	if got ~= want then error((what and what .. ": " or "") .. "expected " .. tostring(want) .. ", got " .. tostring(got), 2) end
end

return assert_values_are_identical
