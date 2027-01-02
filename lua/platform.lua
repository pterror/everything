-- Opens the platform implementation for this computer: loads linux.lua or windows.lua and returns what it makes. Runs outside the sandbox
-- (lua/sandbox.lua): the file that starts a program installs the library's modules and loads this file with dofile.
--
--   open(options) -> a computer.platform_interface Computer, or what linux.lua describes for only_c and companion_of
--
-- The type checker only checks names in this file, linux.lua and windows.lua. linux.system and windows.system prove that the result is a Computer,
-- so these three files return it unchanged: anything they added would be unchecked. What a system needs from LuaJIT goes into the options,
-- such as the garbage collector.
local completed_collection_count = 0
-- Its finalizer runs in the last phase of each collection, also if LuaJIT itself runs it during an allocation.
local function count_next_collection()
	getmetatable(newproxy(true)).__gc = function()
		completed_collection_count = completed_collection_count + 1
		count_next_collection()
	end
end
count_next_collection()
local collector = {
	get_completed_collection_count = function() return completed_collection_count end,
	get_memory_kb = function() return collectgarbage("count") end,
	run_step = function() return collectgarbage("step", 0) end,
	collect_fully = function() collectgarbage() end,
	set_pause = function(percent) collectgarbage("setpause", percent) end,
	set_automatic_collection_threshold = function(threshold_kb)
		-- "restart" with -1 sets the threshold to the current memory times the pause (LUA_GCRESTART in LuaJIT's lj_api.c).
		local previous_pause_percent = collectgarbage("setpause", math.max(100, math.floor(threshold_kb / collectgarbage("count") * 100)))
		collectgarbage("restart", -1)
		collectgarbage("setpause", previous_pause_percent)
	end,
	discard_compiled_code = function() jit.flush() end,
}

return function(options)
	local system_options = { collector = collector }
	for key, value in pairs(options) do system_options[key] = value end
	-- Each path is written out, so that the checker knows what the files return.
	if jit.os == "Windows" then return dofile(options.root .. "/lua/windows.lua")(system_options) end
	return dofile(options.root .. "/lua/linux.lua")(system_options)
end
