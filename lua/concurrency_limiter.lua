-- Limits how many operations run at the same time. The others wait and start in the order in which they came.
local results = require("results")

local M = {}

-- request_slot(on_slot_granted, on_slot_revoked): Calls on_slot_granted later, once a slot is free. Returns release_slot(), which has to be
--   called once the slot isn't needed any more, and can also be called before it is granted.
-- on_slot_revoked: Called if the slot was held for longer than the limiter allows while others wait. The holder then has to stop its work
--   and release the slot.
local ConcurrencyLimiter = {} --: is_interface(ConcurrencyLimiter)
function ConcurrencyLimiter.request_slot(on_slot_granted, on_slot_revoked)
	--: is(on_slot_granted, Function({}, {})); is(on_slot_revoked, Function({}, {}))
	--: returns(Function({}, {}))
end
function ConcurrencyLimiter.count_waiting_slot_requests()
	--: returns(Number)
end

--: SlotRequest = { grant_slot = Function({}, {}), revoke_slot = Function({}, {}), granted_at_ms = Number }

-- max_hold_ms_while_others_wait: nil: slots are never revoked.
function M.create_concurrency_limiter(event_loop, slot_count, max_hold_ms_while_others_wait)
	--: is(event_loop, results.EventLoop); is(slot_count, Number); is(max_hold_ms_while_others_wait, Optional(Number))
	--: returns(ConcurrencyLimiter)
	-- Both from the oldest to the newest.
	local waiting_requests, granted_requests = {}, {} --: is(waiting_requests, List(SlotRequest)); is(granted_requests, List(SlotRequest))
	local function grant_free_slots()
		--: returns()
		while #granted_requests < slot_count and waiting_requests[1] do
			local slot_request = table.remove(waiting_requests, 1)
			if not slot_request then break end
			slot_request.granted_at_ms = event_loop.now_ms()
			granted_requests[#granted_requests + 1] = slot_request
			slot_request.grant_slot()
		end
		if not max_hold_ms_while_others_wait or #waiting_requests == 0 then return end
		local now_ms, next_check_at_ms = event_loop.now_ms(), nil --: is(next_check_at_ms, Optional(Number))
		local overdue_requests = {} --: is(overdue_requests, List(SlotRequest))
		for _, slot_request in ipairs(granted_requests) do
			local overdue_at_ms = slot_request.granted_at_ms + max_hold_ms_while_others_wait
			if overdue_at_ms <= now_ms then
				-- As many as others need.
				if #overdue_requests < #waiting_requests then overdue_requests[#overdue_requests + 1] = slot_request end
			else next_check_at_ms = math.min(next_check_at_ms or overdue_at_ms, overdue_at_ms) end
		end
		if next_check_at_ms then event_loop.schedule(grant_free_slots, next_check_at_ms) end
		for _, slot_request in ipairs(overdue_requests) do slot_request.revoke_slot() end
	end
	return { request_slot = function(on_slot_granted, on_slot_revoked)
		local slot_request = { grant_slot = on_slot_granted, revoke_slot = on_slot_revoked, granted_at_ms = 0 } --: is(slot_request, SlotRequest)
		waiting_requests[#waiting_requests + 1] = slot_request
		event_loop.schedule(grant_free_slots, event_loop.now_ms())
		return function()
			for _, slot_requests in ipairs({ waiting_requests, granted_requests }) do
				for index, other_request in ipairs(slot_requests) do
					if other_request == slot_request then
						table.remove(slot_requests, index)
						return event_loop.schedule(grant_free_slots, event_loop.now_ms())
					end
				end
			end
		end
	end, count_waiting_slot_requests = function() return #waiting_requests end }
end

M.ConcurrencyLimiter = ConcurrencyLimiter
return M
