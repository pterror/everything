-- The command line starts either the app or the program that serves a folder, which doesn't need the app and isn't passed on to a running one.
--: local app_main = require("pdog.startup.main")
local select_app_start = require("pdog.startup.single_instance")

-- outside: As for pdog.startup.single_instance. app_outside: As for pdog.startup.main. Returns what the app has to do at its start. Otherwise the
-- process has ended.
return function(outside, app_outside)
	--: is(outside, select_app_start.Outside); is(app_outside, app_main.Outside)
	--: returns(Optional(select_app_start.Start))
	if (outside.arguments[1] or ""):find("^serve=") then
		local is_served = require("pdog.startup.folder_server")(app_outside, outside.arguments, outside.write_error)
		outside.exit(is_served and 0 or 1)
	end
	return select_app_start(outside)
end
