-- Runs the long calculations of documents in this process, without blocking its event loop.
local results = require("results")
local sliced_computation = require("media.sliced_computation")

local M = {}

function M.create_run_in_slices(event_loop)
	--: is(event_loop, results.EventLoop)
	--: returns(results.RunInSlices)
	return function(calculate, callback)
		return sliced_computation.run_in_slices(event_loop, function(yield)
			calculate(yield)
			local no_value = {} --: is(no_value, results.NoValue)
			return no_value
		end, callback)
	end
end

return M
