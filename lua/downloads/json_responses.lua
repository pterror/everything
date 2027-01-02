-- Handles the JSON responses of download programs.
local results = require("results")
local json = require("web.json")

--: local Json = json.Json

local M = {}

-- Returns a callback for a request whose response holds nothing of interest: it calls callback with only whether the request succeeded.
function M.create_result_callback_that_ignores_response_value(callback)
	--: is(callback, results.ResultCallback(results.NoValue))
	--: returns(results.ResultCallback(Json))
	return function(result)
		--: is(result, results.Result(Json))
		if result.discriminator == "done" then callback(results.success_without_value) else callback(result) end
	end
end

return M
