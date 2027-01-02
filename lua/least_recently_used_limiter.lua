-- Limits how many holders of something expensive there are at the same time, such as open decompressions. A new holder is never refused:
-- the one that was used least recently has to give up instead.
local M = {}

-- mark_holder_used(): Call it at each use.
-- remove_holder(): Call it once nothing is held any more. Can be called several times, also after giving up.
--: LimitedHolder = { mark_holder_used = Function({}, {}), remove_holder = Function({}, {}) }

-- add_holder(give_up): give_up is called, at most once, when a newer holder needs the place. It may not add a holder.
local LeastRecentlyUsedLimiter = {} --: is_interface(LeastRecentlyUsedLimiter)
function LeastRecentlyUsedLimiter.add_holder(give_up)
	--: is(give_up, Function({}, {}))
	--: returns(LimitedHolder)
end

function M.create_least_recently_used_limiter(max_holders)
	--: is(max_holders, Number)
	--: returns(LeastRecentlyUsedLimiter)
	-- From the least to the most recently used.
	local give_up_functions = {} --: is(give_up_functions, List(Function({}, {})))
	return { add_holder = function(give_up)
		-- A function of its own, because several holders can have the same give_up.
		local function give_up_once() give_up() end
		local function remove_holder()
			--: returns(Boolean)
			for index, other_function in ipairs(give_up_functions) do
				if other_function == give_up_once then
					table.remove(give_up_functions, index)
					return true
				end
			end
			return false
		end
		give_up_functions[#give_up_functions + 1] = give_up_once
		local least_recent = #give_up_functions > max_holders and table.remove(give_up_functions, 1) or nil
		if least_recent then least_recent() end
		return { mark_holder_used = function() if remove_holder() then give_up_functions[#give_up_functions + 1] = give_up_once end end, remove_holder = function() remove_holder() end }
	end }
end

M.LeastRecentlyUsedLimiter = LeastRecentlyUsedLimiter
return M
